//! Editing a selection that may span several paragraphs, table cells and
//! other blocks. Every operation here is one undo step.

use super::*;

/// A place in the text: a paragraph and a UTF-16 offset in it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Pos {
    /// The paragraph.
    pub para: ParaRef,
    /// Offset in UTF-16 code units.
    pub at: usize,
}

impl Pos {
    /// A position in a paragraph.
    pub const fn new(para: ParaRef, at: usize) -> Pos {
        Pos { para, at }
    }

    /// Sort key within one area (reading order).
    fn key(&self) -> (usize, Option<(usize, usize, usize)>, usize) {
        (self.para.block, self.para.cell, self.at)
    }
}

/// What [`Document::format_range`] changes; `None` leaves a property alone.
#[derive(Debug, Clone, Default)]
pub struct RangeFormat {
    /// Character attributes of the selected text.
    pub attrs: Option<AttrPatch>,
    /// Kind of the selected paragraphs.
    pub kind: Option<ParaKind>,
    /// Alignment of the selected paragraphs.
    pub align: Option<Align>,
    /// Indent steps, as for [`Document::indent`].
    pub indent: Option<i32>,
}

/// Formatted content copied from a document, to be pasted with
/// [`Document::replace_range`] into this or another one.
#[derive(Debug, Clone, PartialEq)]
pub struct Fragment {
    blocks: Vec<Block>,
    /// Whether a single paragraph was copied as a whole, with its style.
    whole: bool,
}

impl Fragment {
    /// The copied blocks; the first and last paragraph may be partial.
    pub fn blocks(&self) -> &[Block] {
        &self.blocks
    }
}

/// What replaces a selection.
#[derive(Debug, Clone, Copy)]
pub enum Insert<'a> {
    /// Plain text; line breaks start new paragraphs.
    Text(&'a str),
    /// Copied content with its formatting.
    Fragment(&'a Fragment),
}

impl<'a> From<&'a str> for Insert<'a> {
    fn from(text: &'a str) -> Self {
        Insert::Text(text)
    }
}

impl<'a> From<&'a Fragment> for Insert<'a> {
    fn from(fragment: &'a Fragment) -> Self {
        Insert::Fragment(fragment)
    }
}

fn para_len(p: &Paragraph) -> usize {
    p.runs.iter().map(|r| utf16_len(&r.text)).sum()
}

fn check_len(p: &Paragraph) -> Result<()> {
    if p.runs.iter().map(|r| r.text.len()).sum::<usize>() > MAX_PARAGRAPH_LEN {
        return Err(OdfError::limit("paragraph is too long"));
    }
    Ok(())
}

/// Removes `start..end`; a paragraph left empty keeps the attributes the
/// removed text had, for what is typed next.
fn cut(p: &mut Paragraph, start: usize, end: usize) -> Result<()> {
    let attrs = attrs_at(p, start.saturating_add(1));
    let first = split_runs_at(p, start)?;
    let last = split_runs_at(p, end)?;
    p.runs.drain(first..last);
    if p.runs.is_empty() {
        p.runs.push(Run { text: String::new(), attrs });
    }
    p.normalize();
    Ok(())
}

/// Gives `p` the paragraph style of `from`.
fn copy_style(p: &mut Paragraph, from: &Paragraph) {
    p.kind = from.kind;
    p.align = from.align;
    p.indent = from.indent;
    p.space_before = from.space_before;
}

/// Appends the text of `tail` to `p`. If nothing is left of `p` itself, the
/// text keeps its own style (body text after a deleted heading stays so).
fn join(p: &mut Paragraph, tail: Paragraph) -> Result<()> {
    if para_len(&tail) > 0 {
        if para_len(p) == 0 {
            copy_style(p, &tail);
        }
        p.runs.extend(tail.runs);
    }
    p.normalize();
    check_len(p)
}

/// Deletes from offset `x` of paragraph `a` to offset `y` of paragraph `b`
/// and joins the two.
fn cut_list(list: &mut Vec<Paragraph>, (a, x): (usize, usize), (b, y): (usize, usize)) -> Result<()> {
    if a > b || b >= list.len() {
        return Err(bad("no such paragraph"));
    }
    if a == b {
        return cut(&mut list[a], x, y);
    }
    cut(&mut list[b], 0, y)?;
    let tail = std::mem::take(&mut list[b]);
    let len = para_len(&list[a]);
    cut(&mut list[a], x, len)?;
    join(&mut list[a], tail)?;
    list.drain(a + 1..=b);
    Ok(())
}

/// Clears the selected text of a table but keeps its rows and columns.
/// `None` stands for the start or the end of the table.
fn clear_cells(t: &mut Table, from: Option<Pos>, to: Option<Pos>) -> Result<()> {
    let split = |p: Pos| p.para.cell.map(|(r, c, i)| ((r, c), (i, p.at)));
    let (from, to) = (from.and_then(split), to.and_then(split));
    for (r, row) in t.rows.iter_mut().enumerate() {
        for (c, cell) in row.iter_mut().enumerate() {
            if from.is_some_and(|(f, _)| (r, c) < f) || to.is_some_and(|(e, _)| (r, c) > e) {
                continue;
            }
            let Some(last) = cell.last() else { continue };
            let end = (cell.len() - 1, para_len(last));
            let start = from.filter(|(f, _)| *f == (r, c)).map_or((0, 0), |(_, s)| s);
            let end = to.filter(|(e, _)| *e == (r, c)).map_or(end, |(_, e)| e);
            cut_list(cell, start, end)?;
        }
    }
    Ok(())
}

/// Whether `p` is the very end of the table's text.
fn at_table_end(t: &Table, p: Pos) -> bool {
    let Some((r, c, i)) = p.para.cell else { return false };
    r + 1 == t.rows.len()
        && t.rows[r].len() == c + 1
        && t.rows[r][c].len() == i + 1
        && para_len(&t.rows[r][c][i]) == p.at
}

/// Deletes the text and blocks between two checked positions; returns where
/// the caret goes. A table is removed when the selection covers it from
/// outside, and otherwise only loses its selected text.
fn delete(c: &mut Content, from: Pos, to: Pos) -> Result<Pos> {
    let (a, b) = (from.para.block, to.para.block);
    match from.para.area {
        Area::Header => return cut_list(&mut c.header, (a, from.at), (b, to.at)).map(|()| from),
        Area::Footer => return cut_list(&mut c.footer, (a, from.at), (b, to.at)).map(|()| from),
        Area::Body => {}
    }
    if a == b {
        match &mut c.blocks[a] {
            Block::Table(t) => clear_cells(t, Some(from), Some(to))?,
            Block::Paragraph(p) => cut(p, from.at, to.at)?,
            _ => return Err(bad("block has no text")),
        }
        return Ok(from);
    }
    // The last block first: what is left of it, and whether it goes.
    let mut end = b;
    let mut tail = None;
    match &mut c.blocks[b] {
        Block::Paragraph(p) => {
            cut(p, 0, to.at)?;
            if from.para.cell.is_none() {
                tail = Some(std::mem::take(p));
                end = b + 1;
            }
        }
        Block::Table(t) if at_table_end(t, to) => end = b + 1,
        Block::Table(t) => clear_cells(t, None, Some(to))?,
        _ => return Err(bad("block has no text")),
    }
    let mut start = a + 1;
    match &mut c.blocks[a] {
        Block::Paragraph(p) => {
            let len = para_len(p);
            cut(p, from.at, len)?;
            if let Some(tail) = tail {
                join(p, tail)?;
            }
        }
        Block::Table(_) if from.para.cell == Some((0, 0, 0)) && from.at == 0 => start = a,
        Block::Table(t) => clear_cells(t, Some(from), None)?,
        _ => return Err(bad("block has no text")),
    }
    c.blocks.drain(start..end);
    if start > a {
        return Ok(from);
    }
    // The first block went too: the caret goes to what now follows.
    Ok(match c.blocks.get(a) {
        Some(Block::Paragraph(_)) => Pos::new(ParaRef::top(a), 0),
        Some(Block::Table(_)) => Pos::new(ParaRef::in_cell(a, 0, 0, 0), 0),
        _ => {
            c.blocks.insert(a, Block::Paragraph(Paragraph::plain("")));
            Pos::new(ParaRef::top(a), 0)
        }
    })
}

/// Inserts text at `pos`; each line break starts a new paragraph, which
/// continues the kind as [`Document::split_paragraph`] does.
fn insert(c: &mut Content, pos: Pos, text: &str, attrs: TextAttrs) -> Result<Pos> {
    let mut lines = text.split('\n');
    let first = lines.next().unwrap_or_default();
    let rest: Vec<&str> = lines.collect();
    let run = |text: &str| Run { text: text.to_owned(), attrs: attrs.clone() };
    let p = Document::paragraph_mut(c, pos.para)?;
    let idx = split_runs_at(p, pos.at)?;
    if rest.is_empty() {
        p.runs.insert(idx, run(first));
        p.normalize();
        check_len(p)?;
        return Ok(Pos::new(pos.para, pos.at + utf16_len(first)));
    }
    let mut tail = p.runs.split_off(idx);
    p.runs.push(run(first));
    let kind = match p.kind {
        ParaKind::Heading { .. } | ParaKind::Title => ParaKind::Normal,
        other => other,
    };
    let (align, indent) = (p.align, p.indent);
    p.normalize();
    check_len(p)?;
    let count = rest.len();
    let end_at = utf16_len(rest[count - 1]);
    let mut added = Vec::with_capacity(count);
    for (i, line) in rest.iter().enumerate() {
        let mut runs = vec![run(line)];
        if i + 1 == count {
            runs.append(&mut tail);
        }
        let mut p = Paragraph { kind, align, indent, runs, ..Default::default() };
        p.normalize();
        check_len(&p)?;
        added.push(p);
    }
    let r = pos.para;
    let next = r.block + 1;
    let para = match (r.area, r.cell) {
        (Area::Header, _) => {
            c.header.splice(next..next, added);
            ParaRef::header(r.block + count)
        }
        (Area::Footer, _) => {
            c.footer.splice(next..next, added);
            ParaRef::footer(r.block + count)
        }
        (Area::Body, None) => {
            c.blocks.splice(next..next, added.into_iter().map(Block::Paragraph));
            ParaRef::top(r.block + count)
        }
        (Area::Body, Some((row, col, i))) => {
            if let Block::Table(t) = &mut c.blocks[r.block] {
                t.rows[row][col].splice(i + 1..i + 1, added);
            }
            ParaRef::in_cell(r.block, row, col, i + count)
        }
    };
    Ok(Pos::new(para, end_at))
}

/// The part `start..end` of a paragraph, with its style.
fn slice(p: &Paragraph, start: usize, end: usize) -> Result<Paragraph> {
    let mut p = p.clone();
    let len = para_len(&p);
    cut(&mut p, end, len)?;
    cut(&mut p, 0, start)?;
    Ok(p)
}

/// Inserts copied content at `pos`. Table cells, headers and footers take
/// only its paragraphs.
fn insert_fragment(c: &mut Content, pos: Pos, fragment: &Fragment) -> Result<Pos> {
    let r = pos.para;
    let mut blocks = fragment.blocks.clone();
    if r.area != Area::Body || r.cell.is_some() {
        blocks = blocks
            .into_iter()
            .flat_map(|b| match b {
                Block::Paragraph(p) => vec![p],
                Block::Table(t) => t.rows.into_iter().flatten().flatten().collect(),
                _ => Vec::new(),
            })
            .map(Block::Paragraph)
            .collect();
    }
    for block in &mut blocks {
        if let Block::Drawing(canvas) = block {
            for s in &mut canvas.shapes {
                c.next_shape_id = c.next_shape_id.checked_add(1).ok_or_else(|| OdfError::limit("too many shapes"))?;
                s.id = c.next_shape_id;
            }
        }
    }
    let Some(last) = blocks.pop() else { return Ok(pos) };
    let target = Document::paragraph_mut(c, r)?;
    let len = para_len(target);
    let mut head = slice(target, 0, pos.at)?;
    let mut tail = slice(target, pos.at, len)?;
    tail.space_before = 0.0;
    let mut out = Vec::with_capacity(blocks.len() + 2);
    let at;
    if blocks.is_empty() && matches!(last, Block::Paragraph(_)) {
        // Text from within one paragraph goes into this one.
        let Block::Paragraph(p) = last else { return Ok(pos) };
        at = pos.at + para_len(&p);
        if fragment.whole && len == 0 {
            copy_style(&mut head, &p);
        }
        head.runs.extend(p.runs);
        head.runs.extend(tail.runs);
        head.normalize();
        check_len(&head)?;
        out.push(Block::Paragraph(head));
    } else {
        let mut rest = blocks.into_iter().peekable();
        if let Some(Block::Paragraph(_)) = rest.peek() {
            if let Some(Block::Paragraph(p)) = rest.next() {
                if pos.at == 0 {
                    head = p;
                } else {
                    head.runs.extend(p.runs);
                    head.normalize();
                    check_len(&head)?;
                }
                out.push(Block::Paragraph(head));
            }
        } else if pos.at > 0 {
            out.push(Block::Paragraph(head));
        }
        out.extend(rest);
        match last {
            // Copied up to the start of a paragraph: what follows here
            // keeps its own style.
            Block::Paragraph(p) if para_len(&p) == 0 => {
                at = 0;
                out.push(Block::Paragraph(tail));
            }
            Block::Paragraph(mut p) => {
                at = para_len(&p);
                p.runs.extend(tail.runs);
                p.normalize();
                check_len(&p)?;
                out.push(Block::Paragraph(p));
            }
            other => {
                at = 0;
                out.push(other);
                out.push(Block::Paragraph(tail));
            }
        }
    }
    let end = out.len() - 1;
    let paragraphs = |out: Vec<Block>| {
        out.into_iter().filter_map(|b| match b {
            Block::Paragraph(p) => Some(p),
            _ => None,
        })
    };
    let para = match (r.area, r.cell) {
        (Area::Header, _) => {
            c.header.splice(r.block..=r.block, paragraphs(out));
            ParaRef::header(r.block + end)
        }
        (Area::Footer, _) => {
            c.footer.splice(r.block..=r.block, paragraphs(out));
            ParaRef::footer(r.block + end)
        }
        (Area::Body, None) => {
            c.blocks.splice(r.block..=r.block, out);
            ParaRef::top(r.block + end)
        }
        (Area::Body, Some((row, col, i))) => {
            if let Block::Table(t) = &mut c.blocks[r.block] {
                t.rows[row][col].splice(i..=i, paragraphs(out));
            }
            ParaRef::in_cell(r.block, row, col, i + end)
        }
    };
    Ok(Pos::new(para, at))
}

impl Document {
    fn check_range(&self, from: Pos, to: Pos) -> Result<()> {
        if from.para.area != to.para.area {
            return Err(bad("a selection cannot cross into the header or footer"));
        }
        if from.key() > to.key() {
            return Err(bad("range start after end"));
        }
        for p in [from, to] {
            if p.at > para_len(self.paragraph(p.para)?) {
                return Err(bad("offset is past the end of the paragraph"));
            }
        }
        Ok(())
    }

    /// The paragraphs a checked range touches, in reading order, each with
    /// the part that is selected. `whole_only` leaves out a last paragraph
    /// of which only the very start is reached.
    fn range_parts(&self, from: Pos, to: Pos, whole_only: bool) -> Vec<(ParaRef, usize, usize)> {
        let mut out = Vec::new();
        let mut add = |r: ParaRef, p: &Paragraph| {
            let key = (r.block, r.cell);
            if key < (from.para.block, from.para.cell) || key > (to.para.block, to.para.cell) {
                return;
            }
            let start = if r == from.para { from.at } else { 0 };
            let end = if r == to.para { to.at } else { para_len(p) };
            if !(whole_only && r == to.para && r != from.para && end == 0) {
                out.push((r, start, end));
            }
        };
        match from.para.area {
            Area::Header => self.c.header.iter().enumerate().for_each(|(i, p)| add(ParaRef::header(i), p)),
            Area::Footer => self.c.footer.iter().enumerate().for_each(|(i, p)| add(ParaRef::footer(i), p)),
            Area::Body => self.each_body_paragraph(&mut add),
        }
        out
    }

    /// Replaces everything between two positions (in the same area) with
    /// text or copied content, and returns the end of what was inserted. Pictures, drawings and page breaks in between are
    /// deleted, and so are tables the range fully covers; a table the range
    /// starts or ends in keeps its cells. Typing on at the returned
    /// position belongs to the same undo step.
    pub fn replace_range<'a>(&mut self, from: Pos, to: Pos, new: impl Into<Insert<'a>>) -> Result<Pos> {
        self.check_range(from, to)?;
        let first = self.paragraph(from.para)?;
        let attrs = attrs_at(first, if from == to { from.at } else { from.at + 1 });
        self.replace(new.into(), attrs, |c| if from == to { Ok(from) } else { delete(c, from, to) })
    }

    /// Replaces the whole body (the header and footer stay), as
    /// [`Document::replace_range`] does for a range.
    pub fn replace_body<'a>(&mut self, new: impl Into<Insert<'a>>) -> Result<Pos> {
        self.replace(new.into(), TextAttrs::default(), |c| {
            c.blocks = vec![Block::Paragraph(Paragraph::plain(""))];
            Ok(Pos::new(ParaRef::top(0), 0))
        })
    }

    fn replace(&mut self, new: Insert, attrs: TextAttrs, clear: impl FnOnce(&mut Content) -> Result<Pos>) -> Result<Pos> {
        let mut pos = Pos::new(ParaRef::top(0), 0);
        self.break_undo_group();
        let changed = self.try_edit(EditKind::Other, |c| {
            pos = clear(c)?;
            match new {
                Insert::Text("") => {}
                Insert::Text(text) => pos = insert(c, pos, &text.replace("\r\n", "\n").replace('\r', "\n"), attrs)?,
                Insert::Fragment(fragment) => pos = insert_fragment(c, pos, fragment)?,
            }
            ensure_final_paragraph(&mut c.blocks);
            Ok(())
        })?;
        if changed {
            self.last_edit = EditKind::Typing(pos.para);
        }
        Ok(pos)
    }

    /// The plain text between two positions: one line per paragraph, with
    /// tabs between the cells of a table row.
    pub fn range_text(&self, from: Pos, to: Pos) -> Result<String> {
        self.check_range(from, to)?;
        let mut out = String::new();
        let mut last: Option<ParaRef> = None;
        for (r, start, end) in self.range_parts(from, to, false) {
            if let Some(prev) = last {
                let same_row = match (prev.cell, r.cell) {
                    (Some((r0, c0, _)), Some((r1, c1, _))) => prev.block == r.block && r0 == r1 && c0 != c1,
                    _ => false,
                };
                out.push(if same_row { '\t' } else { '\n' });
            }
            let text = self.paragraph(r)?.text();
            out.push_str(&text[utf16_to_byte(&text, start)?..utf16_to_byte(&text, end)?]);
            last = Some(r);
        }
        Ok(out)
    }

    /// Copies what is between two positions with its formatting: pictures,
    /// drawings, page breaks and fully selected tables too. Of a table that
    /// is only partly selected, the paragraphs are copied.
    pub fn copy_range(&self, from: Pos, to: Pos) -> Result<Fragment> {
        self.check_range(from, to)?;
        let whole = from.para == to.para && from.at == 0 && to.at > 0 && to.at == para_len(self.paragraph(to.para)?);
        let mut blocks = Vec::new();
        let mut parts = self.range_parts(from, to, false).into_iter().peekable();
        let mut copy_text = |b: usize, blocks: &mut Vec<Block>| -> Result<()> {
            while let Some((r, start, end)) = parts.next_if(|(r, _, _)| r.block == b) {
                blocks.push(Block::Paragraph(slice(self.paragraph(r)?, start, end)?));
            }
            Ok(())
        };
        for b in from.para.block..=to.para.block {
            match self.c.blocks.get(b).filter(|_| from.para.area == Area::Body) {
                Some(Block::Table(t)) => {
                    let one_cell = from.para == to.para;
                    let from_start = b > from.para.block || (from.para.cell == Some((0, 0, 0)) && from.at == 0);
                    let to_end = b < to.para.block || at_table_end(t, to);
                    let table = (from_start && to_end && !one_cell).then(|| Block::Table(t.clone()));
                    let mut text = Vec::new();
                    copy_text(b, &mut text)?;
                    match table {
                        Some(table) => blocks.push(table),
                        None => blocks.append(&mut text),
                    }
                }
                Some(Block::Paragraph(_)) | None => copy_text(b, &mut blocks)?,
                Some(other) => blocks.push(other.clone()),
            }
        }
        Ok(Fragment { blocks, whole })
    }

    /// Copies the whole body, as [`Document::copy_range`] does a range.
    pub fn copy_body(&self) -> Fragment {
        Fragment { blocks: self.c.blocks.clone(), whole: true }
    }

    /// Formats the text and paragraphs between two positions.
    pub fn format_range(&mut self, from: Pos, to: Pos, format: &RangeFormat) -> Result<()> {
        self.check_range(from, to)?;
        if let Some(patch) = &format.attrs {
            check_link(patch)?;
        }
        let parts = self.range_parts(from, to, true);
        self.edit(EditKind::Other, |c| {
            for (r, start, end) in parts {
                let p = Self::paragraph_mut(c, r)?;
                if let Some(patch) = &format.attrs {
                    patch_paragraph(p, start, end, patch)?;
                }
                if let Some(kind) = format.kind {
                    p.kind = kind.normalized();
                }
                if let Some(align) = format.align {
                    p.align = align;
                }
                if let Some(delta) = format.indent {
                    indent_paragraph(p, delta);
                }
            }
            Ok(())
        })
    }

    /// Converts the text between two positions with `convert`, for example
    /// into another script, as one undo step, and returns the new end. Each
    /// run is converted on its own, so that its formatting stays; text that
    /// shows a field (a page number) is left alone. Pictures, tables and
    /// paragraphs stay where they are.
    pub fn convert_range(&mut self, from: Pos, to: Pos, convert: &dyn Fn(&str) -> String) -> Result<Pos> {
        self.check_range(from, to)?;
        let parts = self.range_parts(from, to, false);
        self.break_undo_group();
        let mut end = to;
        self.edit(EditKind::Other, |c| {
            for (r, start, stop) in parts {
                let p = Self::paragraph_mut(c, r)?;
                let first = split_runs_at(p, start)?;
                let last = split_runs_at(p, stop)?;
                let mut length = 0;
                for run in &mut p.runs[first..last] {
                    if run.attrs.field.is_none() {
                        // Line breaks inside the paragraph must stay where they are.
                        run.text = run.text.split('\n').map(convert).collect::<Vec<_>>().join("\n");
                    }
                    length += utf16_len(&run.text);
                }
                if r == to.para {
                    end = Pos::new(r, start + length);
                }
                p.normalize();
                check_len(p)?;
            }
            Ok(())
        })?;
        self.break_undo_group();
        Ok(end)
    }

    /// Replaces parts of several paragraphs, `(paragraph, start, end, text)`
    /// with at most one part per paragraph, as one undo step.
    pub fn replace_parts(&mut self, parts: &[(ParaRef, usize, usize, String)]) -> Result<()> {
        self.break_undo_group();
        self.edit(EditKind::Other, |c| {
            for (r, start, end, text) in parts {
                if start > end {
                    return Err(bad("range start after end"));
                }
                let p = Self::paragraph_mut(c, *r)?;
                let attrs = attrs_at(p, start.saturating_add(1));
                let first = split_runs_at(p, *start)?;
                let last = split_runs_at(p, *end)?;
                p.runs.splice(first..last, [Run { text: text.clone(), attrs }]);
                p.normalize();
                check_len(p)?;
            }
            Ok(())
        })
    }
}
