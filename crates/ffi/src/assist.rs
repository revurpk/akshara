//! Voice input and AI chat operations. Both run in background threads: the
//! UI starts a session or job, polls it, and stops or cancels it, so no call
//! blocks the UI for longer than a moment.
//!
//! - `voice.*`: microphone recording and offline Whisper transcription. The
//!   model is loaded once per path and kept, so later dictations start fast.
//! - `ai.*`: chat with a local Ollama server (loopback only, see office-ai).

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

use office_ai::{memory, Attachment, Endpoint, Message, Params, Piece, SummaryOf, Think, Whole};
use office_odf::OdfError;
use office_voice::{Options, Recorder, Whisper};
use serde_json::{json, Map, Value};

type R<T> = Result<T, OdfError>;

fn bad(msg: impl Into<String>) -> OdfError {
    OdfError::Invalid(msg.into())
}

fn str_arg<'a>(a: &'a Map<String, Value>, key: &str) -> R<&'a str> {
    a.get(key).and_then(Value::as_str).ok_or_else(|| bad(format!("missing argument '{key}'")))
}

fn id_arg(a: &Map<String, Value>, key: &str) -> R<u64> {
    a.get(key).and_then(Value::as_u64).ok_or_else(|| bad(format!("missing argument '{key}'")))
}

fn next_id() -> u64 {
    static NEXT: AtomicU64 = AtomicU64::new(1);
    NEXT.fetch_add(1, Ordering::Relaxed)
}

/// Runs `work` on a new thread. If that fails or `work` panics, `failed` is
/// called, so that nobody waits forever for a result.
fn spawn(failed: impl Fn(&str) + Clone + Send + 'static, work: impl FnOnce() + Send + 'static) {
    let on_panic = failed.clone();
    let started = std::thread::Builder::new().spawn(move || {
        if std::panic::catch_unwind(std::panic::AssertUnwindSafe(work)).is_err() {
            on_panic("internal error");
        }
    });
    if let Err(e) = started {
        failed(&format!("cannot start a background task: {e}"));
    }
}

/// Most chat messages / characters accepted in one request.
const MAX_MESSAGES: usize = 500;
const MAX_CHAT_CHARS: usize = 4 << 20;
/// Most base64 of pictures and audio in one request.
const MAX_CHAT_MEDIA: usize = 32 << 20;

/// Handles `voice.*` and `ai.*`; `None` for other ops.
pub fn dispatch(op: &str, a: &Map<String, Value>) -> Option<R<Value>> {
    Some(match op {
        "voice.available" => Ok(json!({ "record": office_voice::CAN_RECORD, "languages": office_voice::VOICE_LANGUAGES })),
        "voice.model_info" => {
            str_arg(a, "path").and_then(|p| office_voice::probe(Path::new(p)).map(|i| json!(i)).map_err(|e| bad(e.0)))
        }
        "voice.start" => voice_start(a),
        "voice.transcribe_file" => voice_file(a),
        "voice.status" => voice_status(a),
        "voice.stop" => voice_stop(a),
        "voice.cancel" => voice_cancel(a),
        "ai.models" => (|| {
            let ep = endpoint(a)?;
            let models = office_ai::list_models(&ep).map_err(ai_err)?;
            Ok(json!({ "url": ep.url(), "models": models }))
        })(),
        "ai.model_info" => (|| Ok(json!(office_ai::model_info(&endpoint(a)?, str_arg(a, "model")?).map_err(ai_err)?)))(),
        "ai.chat" => ai_chat(a),
        "ai.ocr" => ai_ocr(a),
        "ai.summary" => ai_summary(a),
        "ai.memory" => ai_memory(a),
        "ai.memory_apply" => memory_apply(a),
        "ai.memory_proposals" => memory_proposals(a),
        "ai.poll" => ai_poll(a),
        "ai.cancel" => ai_cancel(a),
        _ => return None,
    })
}

// ---- voice -------------------------------------------------------------------

enum Phase {
    Recording(Recorder),
    Transcribing,
    Done { text: String, language: String },
    Failed(String),
}

struct Session {
    phase: Phase,
    model: PathBuf,
    options: Options,
    cancel: Arc<AtomicBool>,
    /// Transcribes a file, not a dictation.
    file: bool,
}

fn sessions() -> &'static Mutex<HashMap<u64, Session>> {
    static S: OnceLock<Mutex<HashMap<u64, Session>>> = OnceLock::new();
    S.get_or_init(Default::default)
}

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// The loaded model and the file it came from.
type ModelCache = Mutex<Option<(PathBuf, Arc<Whisper>)>>;

/// Returns the model for `path`, loading it (once) if needed.
fn model(path: &Path) -> Result<Arc<Whisper>, String> {
    static CACHE: OnceLock<ModelCache> = OnceLock::new();
    let cache = CACHE.get_or_init(Default::default);
    // Holding the lock while loading makes concurrent callers wait for one
    // load instead of reading the file twice.
    let mut c = lock(cache);
    if let Some((p, m)) = c.as_ref() {
        if p == path {
            return Ok(Arc::clone(m));
        }
    }
    *c = None; // free the previous model first
    let m = Arc::new(Whisper::load(path).map_err(|e| e.0)?);
    *c = Some((path.to_path_buf(), Arc::clone(&m)));
    Ok(m)
}

fn options(a: &Map<String, Value>) -> Options {
    let language = a.get("language").and_then(Value::as_str).filter(|l| !l.is_empty() && *l != "auto").map(str::to_string);
    let detect_among = a
        .get("among")
        .and_then(Value::as_array)
        .map(|v| v.iter().filter_map(Value::as_str).map(str::to_string).collect())
        .unwrap_or_else(|| office_voice::VOICE_LANGUAGES.iter().map(|s| s.to_string()).collect());
    Options { language, detect_among, cancel: None }
}

fn voice_start(a: &Map<String, Value>) -> R<Value> {
    let path = PathBuf::from(str_arg(a, "model")?);
    office_voice::probe(&path).map_err(|e| bad(e.0))?;
    let recorder = Recorder::start().map_err(|e| bad(e.0))?;
    let cancel = Arc::new(AtomicBool::new(false));
    let mut opts = options(a);
    opts.cancel = Some(Arc::clone(&cancel));
    let id = next_id();
    // Only one dictation at a time: a new one cancels older ones. Files go
    // on: a cancelled transcription ends with only part of the text.
    {
        let mut s = lock(sessions());
        for old in s.values().filter(|s| !s.file) {
            old.cancel.store(true, Ordering::Relaxed);
        }
        s.retain(|_, v| matches!(v.phase, Phase::Transcribing));
        s.insert(id, Session { phase: Phase::Recording(recorder), model: path.clone(), options: opts, cancel, file: false });
    }
    // Load the model while the user speaks.
    spawn(|_| {}, move || {
        // An error is reported when the model is used.
        let _ = model(&path);
    });
    Ok(json!({ "session": id }))
}

fn voice_file(a: &Map<String, Value>) -> R<Value> {
    let path = PathBuf::from(str_arg(a, "model")?);
    office_voice::probe(&path).map_err(|e| bad(e.0))?;
    let audio = str_arg(a, "path")?;
    let limits = office_odf::Limits { max_archive_size: 512 << 20, ..Default::default() };
    let bytes = office_odf::read_file_limited(Path::new(audio), &limits)?;
    let (pcm, rate) = office_voice::read_wav(&bytes).map_err(|e| bad(e.0))?;
    drop(bytes);
    let pcm = office_voice::resample(&pcm, rate, office_voice::SAMPLE_RATE);
    let cancel = Arc::new(AtomicBool::new(false));
    let mut opts = options(a);
    opts.cancel = Some(Arc::clone(&cancel));
    let id = next_id();
    lock(sessions()).insert(id, Session { phase: Phase::Transcribing, model: path.clone(), options: opts.clone(), cancel, file: true });
    spawn(move |e| fail_session(id, e), move || transcribe(id, path, pcm, opts));
    Ok(json!({ "session": id }))
}

fn fail_session(id: u64, error: &str) {
    if let Some(session) = lock(sessions()).get_mut(&id) {
        session.phase = Phase::Failed(error.to_string());
    }
}

fn transcribe(id: u64, path: PathBuf, pcm: Vec<f32>, opts: Options) {
    let result = model(&path).and_then(|m| m.transcribe(&pcm, &opts).map_err(|e| e.0));
    let mut s = lock(sessions());
    if let Some(session) = s.get_mut(&id) {
        session.phase = match result {
            Ok(t) => Phase::Done { text: t.text, language: t.language },
            Err(e) => Phase::Failed(e),
        };
    }
}

fn voice_status(a: &Map<String, Value>) -> R<Value> {
    let id = id_arg(a, "session")?;
    let mut s = lock(sessions());
    let session = s.get(&id).ok_or_else(|| bad("no such voice session"))?;
    let v = match &session.phase {
        Phase::Recording(r) => match r.error() {
            Some(e) => json!({ "state": "error", "error": format!("recording failed: {e}") }),
            None => json!({ "state": "recording", "level": r.level(), "seconds": r.seconds() }),
        },
        Phase::Transcribing => json!({ "state": "transcribing" }),
        Phase::Done { text, language } => json!({ "state": "done", "text": text, "language": language }),
        Phase::Failed(e) => json!({ "state": "error", "error": e }),
    };
    // Finished sessions are reported once, then forgotten.
    if matches!(session.phase, Phase::Done { .. } | Phase::Failed(_)) {
        s.remove(&id);
    }
    Ok(v)
}

fn voice_stop(a: &Map<String, Value>) -> R<Value> {
    let id = id_arg(a, "session")?;
    let (recorder, path, opts) = {
        let mut s = lock(sessions());
        let session = s.get_mut(&id).ok_or_else(|| bad("no such voice session"))?;
        match std::mem::replace(&mut session.phase, Phase::Transcribing) {
            Phase::Recording(r) => (r, session.model.clone(), session.options.clone()),
            other => {
                session.phase = other;
                return Ok(Value::Null);
            }
        }
    };
    spawn(move |e| fail_session(id, e), move || match recorder.finish() {
        Ok(pcm) => transcribe(id, path, pcm, opts),
        Err(e) => fail_session(id, &e.0),
    });
    Ok(Value::Null)
}

fn voice_cancel(a: &Map<String, Value>) -> R<Value> {
    let id = id_arg(a, "session")?;
    if let Some(session) = lock(sessions()).remove(&id) {
        session.cancel.store(true, Ordering::Relaxed);
        // Dropping a recorder stops the microphone.
    }
    Ok(Value::Null)
}

// ---- AI chat -----------------------------------------------------------------

#[derive(Default)]
struct Job {
    text: String,
    thinking: String,
    tokens: Option<u64>,
    context: Option<u64>,
    cut_off: bool,
    complete: bool,
    done: bool,
    error: Option<String>,
    too_long: bool,
    cancel: Arc<AtomicBool>,
}

fn jobs() -> &'static Mutex<HashMap<u64, Job>> {
    static J: OnceLock<Mutex<HashMap<u64, Job>>> = OnceLock::new();
    J.get_or_init(Default::default)
}

fn endpoint(a: &Map<String, Value>) -> R<Endpoint> {
    let url = a.get("url").and_then(Value::as_str).unwrap_or(office_ai::DEFAULT_URL);
    Endpoint::parse(url).map_err(ai_err)
}

fn ai_err(e: office_ai::Error) -> OdfError {
    match e {
        office_ai::Error::NotLocal(_) => bad(e.to_string()),
        _ => OdfError::Io(std::io::Error::other(e.to_string())),
    }
}

/// The `options` of a chat; missing ones are left to the model.
fn chat_params(a: &Map<String, Value>) -> R<Params> {
    let empty = Map::new();
    let o = match a.get("options") {
        None | Some(Value::Null) => &empty,
        Some(v) => v.as_object().ok_or_else(|| bad("'options' must be an object"))?,
    };
    let number = |key: &str| match o.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(v) => v.as_f64().map(Some).ok_or_else(|| bad(format!("'{key}' must be a number"))),
    };
    let integer = |key: &str| match o.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(v) => v.as_u64().and_then(|n| u32::try_from(n).ok()).map(Some).ok_or_else(|| bad(format!("'{key}' must be an integer"))),
    };
    let think = match o.get("think") {
        None | Some(Value::Null) => None,
        Some(v) => Some(v.as_str().and_then(Think::parse).ok_or_else(|| bad("unknown thinking mode"))?),
    };
    let params = Params {
        think,
        whole: if a.get("whole").and_then(Value::as_bool).unwrap_or(false) { Whole::Messages } else { Whole::Nothing },
        format: None,
        temperature: number("temperature")?,
        num_ctx: integer("num_ctx")?,
        num_predict: integer("num_predict")?,
        top_p: number("top_p")?,
        top_k: integer("top_k")?,
        repeat_penalty: number("repeat_penalty")?,
        seed: integer("seed")?,
    };
    params.check().map_err(|name| bad(format!("'{name}' is out of range")))?;
    Ok(params)
}

/// The `files` of a chat message.
fn attachments(m: &Value) -> R<Vec<Attachment>> {
    let Some(files) = m.get("files").and_then(Value::as_array) else { return Ok(Vec::new()) };
    let text = |f: &Value, key: &str| f.get(key).and_then(Value::as_str).map(str::to_string).ok_or_else(|| bad("files need a name and text"));
    let media = |f: &Value| match f.get("media").and_then(Value::as_array) {
        Some(list) => list.iter().map(|m| m.as_str().map(str::to_string).ok_or_else(|| bad("media are base64 strings"))).collect(),
        None => Ok(Vec::new()),
    };
    files.iter().map(|f| Ok(Attachment { name: text(f, "name")?, text: text(f, "text")?, media: media(f)? })).collect()
}

fn ai_chat(a: &Map<String, Value>) -> R<Value> {
    let ep = endpoint(a)?;
    let model = str_arg(a, "model")?.to_string();
    let params = chat_params(a)?;
    let list = a.get("messages").and_then(Value::as_array).ok_or_else(|| bad("missing argument 'messages'"))?;
    if list.len() > MAX_MESSAGES {
        return Err(OdfError::limit("the conversation is too long"));
    }
    let mut messages = Vec::with_capacity(list.len() + 1);
    if a.get("document").and_then(Value::as_bool).unwrap_or(true) {
        messages.push(Message::system(office_ai::DOCUMENT_PROMPT));
    }
    // The memory never leaves the computer: without "allow_cloud", the job
    // checks that the model is local before anything is sent.
    let cloud = a.get("allow_cloud").and_then(Value::as_bool).unwrap_or(false);
    match memory::chat_prompt(&strings(a, "memory", memory::MAX_NOTES)?) {
        Some(_) if cloud => return Err(bad("the memory is not sent to cloud models")),
        Some(prompt) => messages.push(Message::system(prompt)),
        None => {}
    }
    let (mut chars, mut media) = (0, 0);
    for m in list {
        let role = m.get("role").and_then(Value::as_str).unwrap_or("user");
        if !matches!(role, "user" | "assistant" | "system") {
            return Err(bad(format!("unknown chat role '{role}'")));
        }
        let content = m.get("content").and_then(Value::as_str).unwrap_or("");
        let message = Message { role: role.to_string(), ..Message::user(content) }.with_files(attachments(m)?);
        chars += message.content.len();
        media += message.images.iter().map(String::len).sum::<usize>();
        messages.push(message);
    }
    if chars > MAX_CHAT_CHARS || media > MAX_CHAT_MEDIA {
        return Err(OdfError::limit("the conversation is too long"));
    }
    Ok(start_job(a, ep, model, messages, |_, _| Ok(params)))
}

/// Reads the text in a picture of a page.
fn ai_ocr(a: &Map<String, Value>) -> R<Value> {
    let ep = endpoint(a)?;
    let model = str_arg(a, "model")?.to_string();
    let picture = str_arg(a, "picture")?;
    if picture.len() > MAX_CHAT_MEDIA {
        return Err(OdfError::limit("the picture is too large"));
    }
    let message = Message { images: vec![picture.to_string()], ..Message::user(office_ai::OCR_PROMPT) };
    Ok(start_job(a, ep, model, vec![message], office_ai::ocr_params))
}

/// Summarises text. Nothing is left out of it: if it is too long, the job
/// fails (see `too_long`).
fn ai_summary(a: &Map<String, Value>) -> R<Value> {
    let ep = endpoint(a)?;
    let model = str_arg(a, "model")?.to_string();
    let of = match str_arg(a, "of")? {
        "document" => SummaryOf::Document,
        "part" => SummaryOf::Part,
        "some_parts" => SummaryOf::SomeParts,
        "all_parts" => SummaryOf::AllParts,
        other => return Err(bad(format!("cannot summarise '{other}'"))),
    };
    let words = a.get("words").and_then(Value::as_u64).and_then(|n| u32::try_from(n).ok()).ok_or_else(|| bad("missing argument 'words'"))?;
    let (text, request) = (str_arg(a, "text")?, a.get("request").and_then(Value::as_str).unwrap_or(""));
    if text.len() + request.len() > MAX_CHAT_CHARS {
        return Err(OdfError::limit("the text is too long"));
    }
    let params = Params { whole: Whole::MessagesAndAnswer, ..chat_params(a)? };
    let messages = office_ai::summary_messages(of, text, words, request);
    Ok(start_job(a, ep, model, messages, |ep, _| office_ai::check_whole(ep).map(|()| params)))
}

/// A list of at most `most` strings; empty if it is missing.
fn strings(a: &Map<String, Value>, key: &str, most: usize) -> R<Vec<String>> {
    let Some(list) = a.get(key).filter(|v| !v.is_null()) else { return Ok(Vec::new()) };
    let list = list.as_array().ok_or_else(|| bad(format!("'{key}' must be a list")))?;
    if list.len() > most {
        return Err(OdfError::limit(format!("'{key}' has too many entries")));
    }
    list.iter().map(|v| v.as_str().map(str::to_string).ok_or_else(|| bad(format!("'{key}' must be a list of strings")))).collect()
}

/// The `notes` of the long-term memory.
fn notes(a: &Map<String, Value>) -> R<Vec<memory::Note>> {
    let list = a.get("notes").cloned().unwrap_or(Value::Array(Vec::new()));
    let notes: Vec<memory::Note> = serde_json::from_value(list).map_err(|e| bad(format!("bad memory notes: {e}")))?;
    if notes.len() > memory::MAX_NOTES || notes.iter().any(|n| n.text.chars().count() > memory::MAX_NOTE_CHARS) {
        return Err(OdfError::limit("too many or too long memory notes"));
    }
    Ok(notes)
}

/// Asks which notes of the long-term memory to change after the user wrote
/// `said`, or (with `file: {name, text, media?, part?, parts?}`) after
/// reading a file. Nothing is left out: if it is too long, the job fails (see
/// `too_long`) and the app sends less.
fn ai_memory(a: &Map<String, Value>) -> R<Value> {
    let ep = endpoint(a)?;
    let model = str_arg(a, "model")?.to_string();
    if a.get("allow_cloud").and_then(Value::as_bool).unwrap_or(false) {
        return Err(bad("the memory is not sent to cloud models"));
    }
    let notes = notes(a)?;
    let messages = match a.get("file").filter(|v| !v.is_null()) {
        Some(file) => {
            let f = file.as_object().ok_or_else(|| bad("'file' must be an object"))?;
            let (name, text) = (str_arg(f, "name")?, str_arg(f, "text")?);
            let media = strings(f, "media", MAX_MESSAGES)?;
            if text.chars().count() > memory::MAX_SAID_CHARS || media.iter().map(String::len).sum::<usize>() > MAX_CHAT_MEDIA {
                return Err(OdfError::limit("the file is too long"));
            }
            let number = |key: &str| f.get(key).and_then(Value::as_u64).and_then(|n| usize::try_from(n).ok()).unwrap_or(1);
            memory::file_messages(&notes, name, text, number("part"), number("parts"), media)
        }
        None => {
            let said = strings(a, "said", MAX_MESSAGES)?;
            if said.is_empty() || said.iter().map(|s| s.chars().count()).sum::<usize>() > memory::MAX_SAID_CHARS {
                return Err(OdfError::limit("too much or nothing to remember"));
            }
            memory::consolidation_messages(&notes, &said)
        }
    };
    let params = Params { whole: Whole::MessagesAndAnswer, format: Some(memory::schema()), ..chat_params(a)? };
    Ok(start_job(a, ep, model, messages, |ep, _| office_ai::check_whole(ep).map(|()| params)))
}

/// The changes in a finished `ai.memory` job's `answer` that would change
/// the notes, for the user to accept or reject.
fn memory_proposals(a: &Map<String, Value>) -> R<Value> {
    Ok(json!({ "operations": memory::proposals(&notes(a)?, str_arg(a, "answer")?).map_err(bad)? }))
}

/// The notes after the changes in a finished `ai.memory` job's `answer`.
fn memory_apply(a: &Map<String, Value>) -> R<Value> {
    let now = a.get("now").and_then(Value::as_u64).unwrap_or(0);
    let notes = memory::apply(&notes(a)?, str_arg(a, "answer")?, str_arg(a, "source")?, now).map_err(bad)?;
    Ok(json!({ "notes": notes }))
}

/// Sends messages in the background, with the `params` for the model.
fn start_job(
    a: &Map<String, Value>,
    ep: Endpoint,
    model: String,
    messages: Vec<Message>,
    params: impl FnOnce(&Endpoint, &str) -> office_ai::Result<Params> + Send + 'static,
) -> Value {
    let allow_cloud = a.get("allow_cloud").and_then(Value::as_bool).unwrap_or(false);
    let id = next_id();
    let cancel = Arc::new(AtomicBool::new(false));
    lock(jobs()).insert(id, Job { cancel: Arc::clone(&cancel), ..Job::default() });
    let failed = move |e: &str| {
        if let Some(job) = lock(jobs()).get_mut(&id) {
            job.done = true;
            job.error = Some(e.to_string());
        }
    };
    spawn(failed, move || {
        // Asked again before anything is sent: the model may have become a
        // cloud model since it was chosen.
        let allowed = if allow_cloud { Ok(()) } else { office_ai::check_local(&ep, &model) };
        let result = allowed.and_then(|()| params(&ep, &model)).and_then(|params| {
            let reply = office_ai::chat(&ep, &model, &messages, &params, |piece| {
                if cancel.load(Ordering::Relaxed) {
                    return false;
                }
                match lock(jobs()).get_mut(&id) {
                    Some(job) => {
                        match piece {
                            Piece::Text(s) => job.text.push_str(s),
                            Piece::Thinking(s) => job.thinking.push_str(s),
                        }
                        true
                    }
                    None => false,
                }
            })?;
            // Asked now, while the model is still loaded, and without the lock.
            let context = reply.tokens.and_then(|_| office_ai::context_size(&ep, &model, &params));
            Ok((reply, context))
        });
        if let Some(job) = lock(jobs()).get_mut(&id) {
            job.done = true;
            match result {
                Ok((reply, context)) => {
                    (job.tokens, job.context) = (reply.tokens, context);
                    (job.cut_off, job.complete) = (reply.cut_off, reply.complete);
                }
                Err(e) => {
                    job.too_long = matches!(e, office_ai::Error::TooLong(_));
                    job.error = Some(e.to_string());
                }
            }
        }
    });
    json!({ "job": id })
}

fn ai_poll(a: &Map<String, Value>) -> R<Value> {
    let id = id_arg(a, "job")?;
    let mut j = lock(jobs());
    let job = j.get(&id).ok_or_else(|| bad("no such chat request"))?;
    let v = json!({
        "text": job.text, "thinking": job.thinking, "done": job.done, "error": job.error,
        "tokens": job.tokens, "context": job.context, "cut_off": job.cut_off, "complete": job.complete, "too_long": job.too_long,
    });
    if job.done {
        j.remove(&id);
    }
    Ok(v)
}

fn ai_cancel(a: &Map<String, Value>) -> R<Value> {
    let id = id_arg(a, "job")?;
    if let Some(job) = lock(jobs()).remove(&id) {
        job.cancel.store(true, Ordering::Relaxed);
    }
    Ok(Value::Null)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_panic_in_the_background_is_reported() {
        let (send, receive) = std::sync::mpsc::channel();
        spawn(move |e| send.send(e.to_string()).expect("send"), || {
            // Also leaves the lock poisoned.
            let _jobs = lock(jobs());
            std::panic::panic_any("this panic is part of the test");
        });
        assert_eq!(receive.recv_timeout(std::time::Duration::from_secs(10)).as_deref(), Ok("internal error"));
        assert!(ai_poll(json!({ "job": 0 }).as_object().expect("object")).is_err(), "the jobs can still be used");
    }
}
