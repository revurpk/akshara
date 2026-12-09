//! Talks to a fake Ollama server on the loopback interface.

use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::thread;

use office_ai::{chat, check_local, check_whole, context_size, list_models, model_info, ocr_params, Endpoint, Error, Message, Params, Piece, Think, Whole};

/// Serves connections with `reply(request_line, body)`.
fn serve(reply: impl Fn(&str, &str) -> String + Send + 'static) -> Endpoint {
    let l = TcpListener::bind("127.0.0.1:0").expect("bind");
    let port = l.local_addr().expect("addr").port();
    thread::spawn(move || {
        for s in l.incoming() {
            let s = s.expect("accept");
            let mut r = BufReader::new(s.try_clone().expect("clone"));
            let mut first = String::new();
            r.read_line(&mut first).expect("request line");
            let mut len = 0;
            loop {
                let mut h = String::new();
                r.read_line(&mut h).expect("header");
                if h.trim().is_empty() {
                    break;
                }
                if let Some(v) = h.to_ascii_lowercase().strip_prefix("content-length:") {
                    len = v.trim().parse().expect("length");
                }
            }
            let mut body = vec![0; len];
            r.read_exact(&mut body).expect("body");
            let out = reply(&first, &String::from_utf8_lossy(&body));
            (&s).write_all(out.as_bytes()).expect("write");
        }
    });
    Endpoint::parse(&format!("http://127.0.0.1:{port}")).expect("endpoint")
}

fn plain(body: &str) -> String {
    format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{body}", body.len())
}

fn chunked(parts: &[&str]) -> String {
    let mut s = String::from("HTTP/1.1 200 OK\r\nContent-Type: application/x-ndjson\r\nTransfer-Encoding: chunked\r\n\r\n");
    for p in parts {
        s.push_str(&format!("{:x}\r\n{p}\r\n", p.len()));
    }
    s.push_str("0\r\n\r\n");
    s
}

#[test]
fn lists_models() {
    let ep = serve(|req, _| {
        assert!(req.starts_with("GET /api/tags "));
        plain(
            r#"{"models":[{"name":"qwen2.5:7b","size":4683087332,"details":{"parameter_size":"7.6B"}},{"name":"llama3.2:3b","size":2019393189},
            {"name":"work","size":384,"remote_model":"gpt-oss:120b","remote_host":"https://ollama.com:443"}]}"#,
        )
    });
    let m = list_models(&ep).expect("models");
    assert_eq!(m.iter().map(|m| m.cloud).collect::<Vec<_>>(), [false, false, true]);
    assert_eq!(m[0].name, "llama3.2:3b");
    assert_eq!(m[1].parameters, "7.6B");
}

#[test]
fn only_local_models_pass_the_check() {
    let ep = serve(|req, _| {
        assert!(req.starts_with("GET /api/tags "));
        plain(r#"{"models":[{"name":"work:latest","remote_host":"https://ollama.com:443"},{"name":"llama3.2:3b"}]}"#)
    });
    assert_eq!(check_local(&ep, "llama3.2:3b"), Ok(()));
    for name in ["work", "work:latest", "Work", "x:120b-cloud"] {
        assert_eq!(check_local(&ep, name), Err(Error::Cloud(name.into())));
    }
    let broken = serve(|_, _| "HTTP/1.1 500 Oops\r\n\r\n".into());
    assert!(check_local(&broken, "llama3.2:3b").is_err(), "not known means not allowed");
}

#[test]
fn limits_that_come_with_a_model_are_kept_for_ocr() {
    let ep = serve(|_, body| match body.contains("own") {
        true => plain(r#"{"parameters":"num_ctx                        4096\nstop \"num_predict\"\ntemperature 1"}"#),
        false => plain("{}"),
    });
    let params = |model| ocr_params(&ep, model).map(|p| (p.think, p.temperature, p.num_ctx, p.num_predict));
    assert_eq!(params("plain"), Ok((Some(Think::Switch(false)), Some(0.0), Some(16384), Some(8192))));
    assert_eq!(params("own"), Ok((Some(Think::Switch(false)), Some(0.0), None, Some(8192))));
}

#[test]
fn nothing_is_left_out_if_asked() {
    // Both are real answers of Ollama 0.40.13.
    let error = r#"{"error":"request (11717 tokens) exceeds the available context size (4096 tokens), try increasing it"}"#;
    for status in ["400 Bad Request", "200 OK"] {
        let ep = serve(move |_, body| {
            let whole = body.contains(r#""truncate":false"#);
            assert_eq!(body.contains(r#""shift":false"#), body.contains("answer too"));
            let reply = if whole { error } else { r#"{"message":{"content":"made up"},"done":true}"# };
            format!("HTTP/1.1 {}\r\nContent-Length: {}\r\n\r\n{reply}", if whole { status } else { "200 OK" }, reply.len())
        });
        let ask = |whole, text: &str| chat(&ep, "m", &[Message::user(text)], &Params { whole, ..Params::default() }, |_| true);
        assert!(matches!(ask(Whole::Messages, "x"), Err(Error::TooLong(e)) if e.contains("11717")), "{status}");
        assert!(matches!(ask(Whole::MessagesAndAnswer, "answer too"), Err(Error::TooLong(_))), "{status}");
        assert_eq!(ask(Whole::Nothing, "x").map(|r| r.text), Ok("made up".into()));
    }
}

#[test]
fn old_versions_cannot_promise_to_leave_nothing_out() {
    let check = |version: &'static str| {
        let ep = serve(move |req, _| {
            assert!(req.starts_with("GET /api/version "));
            plain(&format!(r#"{{"version":"{version}"}}"#))
        });
        check_whole(&ep).is_ok()
    };
    for ok in ["0.12.6", "0.12.6-rc1", "0.13.0", "0.40.13", "1.0.0", "0.0.0"] {
        assert!(check(ok), "{ok}");
    }
    for old in ["0.12.5", "0.9.10", "", "new", "0.12"] {
        assert!(!check(old), "{old}");
    }
}

#[test]
fn a_reply_that_ends_early_is_not_complete() {
    let reply = |done| {
        let ep = serve(move |_, _| chunked(&[&format!("{{\"message\":{{\"content\":\"one\"}},\"done\":{done}}}\n")]));
        chat(&ep, "m", &[Message::user("x")], &Params::default(), |_| true).expect("chat")
    };
    assert_eq!((reply(true).complete, reply(false).complete), (true, false));
}

#[test]
fn streams_a_chat() {
    let ep = serve(|req, body| {
        assert!(req.starts_with("POST /api/chat "));
        assert!(body.contains(r#""stream":true"#) && body.contains("namaste"));
        assert!(!body.contains("options") && !body.contains("think"), "the defaults are not sent: {body}");
        // A line split across chunks, Telugu text, then done.
        chunked(&[
            "{\"message\":{\"role\":\"assistant\",\"content\":\"# Hel\"},\"done\":false}\n{\"message\":{\"role\":\"assi",
            "stant\",\"content\":\"lo \u{c24}\u{c46}\"},\"done\":false}\n",
            "{\"message\":{\"role\":\"assistant\",\"content\":\"\"},\"done\":true}\n",
        ])
    });
    let mut pieces = Vec::new();
    let reply = chat(&ep, "m", &[Message::user("namaste")], &Params::default(), |p| {
        pieces.push(format!("{p:?}"));
        true
    })
    .expect("chat");
    assert_eq!(reply.text, "# Hello \u{c24}\u{c46}");
    assert_eq!((reply.tokens, reply.cut_off), (None, false));
    assert_eq!(pieces.len(), 2);
}

#[test]
fn stopping_early_keeps_the_text_so_far() {
    let ep = serve(|_, _| chunked(&["{\"message\":{\"content\":\"one \"}}\n", "{\"message\":{\"content\":\"two\"}}\n"]));
    let reply = chat(&ep, "m", &[Message::user("x")], &Params::default(), |_| false).expect("chat");
    assert_eq!(reply.text, "one ");
}

#[test]
fn server_errors_are_reported() {
    let ep = serve(|_, _| {
        let body = r#"{"error":"model 'nope' not found"}"#;
        format!("HTTP/1.1 404 Not Found\r\nContent-Length: {}\r\n\r\n{body}", body.len())
    });
    assert_eq!(chat(&ep, "nope", &[Message::user("x")], &Params::default(), |_| true), Err(Error::Server("model 'nope' not found".into())));
}

#[test]
fn sends_parameters_and_reports_thinking_and_tokens() {
    let ep = serve(|req, body| {
        if req.starts_with("POST /api/show ") {
            return plain(r#"{"capabilities":["completion","thinking"]}"#);
        }
        let v: serde_json::Value = serde_json::from_str(body).expect("json");
        assert_eq!(v["think"], "low");
        assert_eq!(v["options"], serde_json::json!({ "temperature": 0.5, "num_ctx": 8192, "seed": 7 }));
        assert_eq!(v["format"], serde_json::json!({ "type": "object" }), "the schema is not an option");
        chunked(&[
            "{\"message\":{\"content\":\"\",\"thinking\":\"Hmm\"}}\n{\"message\":{\"content\":\"Yes\"}}\n",
            "{\"message\":{\"content\":\"\"},\"done\":true,\"done_reason\":\"length\",\"prompt_eval_count\":100,\"eval_count\":20}\n",
        ])
    });
    let params = Params {
        think: Think::parse("low"),
        format: Some(serde_json::json!({ "type": "object" })),
        temperature: Some(0.5),
        num_ctx: Some(8192),
        seed: Some(7),
        ..Default::default()
    };
    let mut thought = String::new();
    let reply = chat(&ep, "m", &[Message::user("x")], &params, |p| {
        if let Piece::Thinking(t) = p {
            thought.push_str(t);
        }
        true
    })
    .expect("chat");
    assert_eq!((reply.text.as_str(), reply.thinking.as_str(), thought.as_str()), ("Yes", "Hmm", "Hmm"));
    assert_eq!((reply.tokens, reply.cut_off), (Some(120), true));
}

#[test]
fn models_that_cannot_think_are_not_asked_to() {
    let ep = serve(|req, body| {
        if req.starts_with("POST /api/show ") {
            return plain(r#"{"capabilities":["completion"]}"#);
        }
        assert!(!body.contains("think"), "{body}");
        chunked(&["{\"message\":{\"content\":\"ok\"},\"done\":true}\n"])
    });
    let params = Params { think: Think::parse("on"), ..Default::default() };
    assert_eq!(chat(&ep, "m", &[Message::user("x")], &params, |_| true).expect("chat").text, "ok");
}

#[test]
fn model_details_and_context_size() {
    let ep = serve(|req, body| {
        if req.starts_with("GET /api/ps ") {
            return plain(r#"{"models":[{"name":"other:1b","context_length":1},{"name":"loaded:latest","context_length":4096}]}"#);
        }
        let remote = if body.contains("remote") { r#","remote_host":"https://ollama.com:443""# } else { "" };
        plain(&format!(r#"{{"model_info":{{"general.architecture":"llama","llama.context_length":131072}}{remote}}}"#))
    });
    let info = model_info(&ep, "m").expect("info");
    assert_eq!((info.context_length, info.thinking, info.cloud), (Some(131_072), None, false));
    let with = |num_ctx| Params { num_ctx, ..Default::default() };
    assert_eq!(context_size(&ep, "loaded", &with(Some(8192))), Some(4096), "what Ollama really uses");
    assert_eq!(context_size(&ep, "m", &with(Some(8192))), Some(8192));
    assert_eq!(context_size(&ep, "m", &with(Some(1 << 20))), Some(131_072));
    assert_eq!(context_size(&ep, "m", &with(None)), None);
    assert_eq!(context_size(&ep, "remote", &with(Some(8192))), Some(131_072));
}

#[test]
fn nothing_listening() {
    let port = TcpListener::bind("127.0.0.1:0").expect("bind").local_addr().expect("addr").port();
    let ep = Endpoint::parse(&format!("http://127.0.0.1:{port}")).expect("endpoint");
    assert_eq!(list_models(&ep), Err(Error::NotRunning));
}

/// Accepts one connection and lets `reply` write to it until it fails.
fn serve_raw(reply: impl Fn(&mut std::net::TcpStream) -> std::io::Result<()> + Send + 'static) -> Endpoint {
    let l = TcpListener::bind("127.0.0.1:0").expect("bind");
    let port = l.local_addr().expect("addr").port();
    thread::spawn(move || {
        let (mut s, _) = l.accept().expect("accept");
        while reply(&mut s).is_ok() {}
    });
    Endpoint::parse(&format!("http://127.0.0.1:{port}")).expect("endpoint")
}

#[test]
fn a_server_that_trickles_data_cannot_hold_the_model_list_up() {
    let ep = serve_raw(|s| {
        thread::sleep(std::time::Duration::from_millis(200));
        s.write_all(b"x")
    });
    let start = std::time::Instant::now();
    assert!(matches!(list_models(&ep), Err(Error::Io(_))));
    let took = start.elapsed().as_secs();
    assert!((8..20).contains(&took), "took {took} s");
}

#[test]
fn endless_headers_are_refused() {
    let line = serve_raw(|s| s.write_all(&[b'x'; 4096]));
    assert!(list_models(&line).expect_err("long line").to_string().contains("too long"));
    let many = serve_raw(|s| s.write_all(b"HTTP/1.1 200 OK\r\n"));
    assert!(list_models(&many).expect_err("many headers").to_string().contains("too many headers"));
}
