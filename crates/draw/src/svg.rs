//! The only way SVG reaches usvg / resvg.
//!
//! usvg converts an SVG recursively and follows references (`use`, patterns,
//! markers, masks, clip paths, `feImage`) without limiting how long a chain
//! of them is or how much it multiplies. A picture of a few kilobytes could
//! overflow the stack or use up the memory, and neither can be caught. So:
//!
//! * [`check`] first works out, without recursion, upper bounds for how deep
//!   and how large the picture can become, and refuses it if they are too
//!   high.
//! * [`with_tree`] then parses (and renders) it on a thread whose stack is
//!   several times what that depth needs.
//! * Files are never read and nested `data:` pictures (which `check` has not
//!   seen) are never loaded.

use office_odf::{OdfError, Result};
use resvg::usvg::{self, fontdb};
use roxmltree::{Document, Node, NodeId};
use std::collections::{HashMap, HashSet};
use std::sync::Arc;

/// Deepest XML nesting, and deepest nesting after `use` is expanded.
const MAX_NESTING: u32 = 256;
/// Most levels on any path through elements and the references they follow.
const MAX_DEPTH: u64 = 1024;
/// Most elements (longer ones count more) after every reference is expanded.
const MAX_COST: u64 = 1_000_000;
/// Most XML nodes.
const MAX_NODES: u32 = 2_000_000;
/// Most references, and most CSS rule / element pairs, looked at.
const MAX_REFERENCES: usize = 1_000_000;
const MAX_CSS_MATCHES: usize = 50_000_000;
/// Release builds of usvg need up to 4 KiB of stack per level; this leaves
/// 32 KiB, for other compilers, platforms and debug builds.
const STACK: usize = 32 << 20;

/// Refuses SVG with entity declarations: unlike the ODF parser, the SVG
/// parser accepts a DTD, so entity expansion ("billion laughs") is cut off
/// here.
fn check_entities(bytes: &[u8]) -> Result<()> {
    if bytes.windows(8).any(|w| w == b"<!ENTITY") {
        return Err(OdfError::unsupported("SVG pictures with entity declarations"));
    }
    Ok(())
}

/// Checks `bytes`, parses them and runs `work` on the result, all on a
/// thread with a large stack. `fonts` are needed only for drawing text.
pub(crate) fn with_tree<T: Send>(
    bytes: &[u8],
    fonts: Option<Arc<fontdb::Database>>,
    work: impl FnOnce(&usvg::Tree) -> Result<T> + Send,
) -> Result<T> {
    on_large_stack(move || {
        check(bytes)?;
        let mut opt = usvg::Options { max_depth: MAX_NESTING, ..usvg::Options::default() };
        if let Some(fonts) = fonts {
            opt.fontdb = fonts;
        }
        // Never touch the file system (or, through a Windows network path,
        // the network) for <image href="…">, and load no nested pictures.
        opt.resources_dir = None;
        opt.image_href_resolver.resolve_string = Box::new(|_, _| None);
        opt.image_href_resolver.resolve_data = Box::new(|_, _, _| None);
        // `work` must not outlive the tree: dropping a tree recurses too.
        let tree = usvg::Tree::from_data(bytes, &opt).map_err(|e| OdfError::invalid(format!("invalid SVG: {e}")))?;
        work(&tree)
    })
}

fn on_large_stack<T: Send>(work: impl FnOnce() -> Result<T> + Send) -> Result<T> {
    std::thread::scope(|scope| {
        let thread = std::thread::Builder::new().name("svg".into()).stack_size(STACK).spawn_scoped(scope, work)?;
        thread.join().unwrap_or_else(|_| Err(OdfError::invalid("this SVG picture cannot be drawn")))
    })
}

fn too_complex() -> OdfError {
    OdfError::limit("SVG picture is too complex")
}

/// How a reference multiplies.
#[derive(Clone, Copy, PartialEq)]
enum Per {
    /// Followed once: `mask`, `clip-path`, `filter`.
    Element,
    /// Inherited, so followed for every shape inside: `fill`, `stroke`.
    Shape,
    /// Inherited, and followed for every vertex inside: `marker-*`.
    Vertex,
}

impl Per {
    fn property(name: &str) -> Per {
        if name.starts_with("marker") {
            Per::Vertex
        } else if matches!(name, "mask" | "clip-path" | "filter") {
            Per::Element
        } else {
            Per::Shape
        }
    }
}

/// Calls `found` with the id of every `url(#id)` in `text`, read like
/// svgtypes does.
fn url_ids(text: &str, mut found: impl FnMut(&str)) {
    let mut rest = text;
    while let Some(i) = rest.find("url(") {
        rest = &rest[i + 4..];
        let s = rest.trim_start();
        let (s, end): (&str, &[char]) = match s.chars().next() {
            Some('"') => (&s[1..], &['"']),
            Some('\'') => (&s[1..], &['\'']),
            _ => (s, &[' ', ')']),
        };
        if let Some(id) = s.trim_start().strip_prefix('#') {
            found(id.split(end).next().unwrap_or(id).trim_end());
        }
    }
}

/// Matches CSS selectors exactly like usvg.
struct CssNode<'a, 'input>(Node<'a, 'input>);

impl simplecss::Element for CssNode<'_, '_> {
    fn parent_element(&self) -> Option<Self> {
        self.0.parent_element().map(CssNode)
    }

    fn prev_sibling_element(&self) -> Option<Self> {
        self.0.prev_sibling_element().map(CssNode)
    }

    fn has_local_name(&self, name: &str) -> bool {
        self.0.tag_name().name() == name
    }

    fn attribute_matches(&self, name: &str, operator: simplecss::AttributeOperator) -> bool {
        self.0.attribute(name).is_some_and(|v| operator.matches(v))
    }

    fn pseudo_class_matches(&self, class: simplecss::PseudoClass) -> bool {
        matches!(class, simplecss::PseudoClass::FirstChild) && self.prev_sibling_element().is_none()
    }
}

/// Upper bounds for one element with everything inside and referenced.
#[derive(Clone, Copy, Default)]
struct Bounds {
    depth: u64,
    cost: u64,
    shapes: u64,
    vertices: u64,
}

#[derive(Clone, Copy, PartialEq)]
enum State {
    New,
    Open,
    Done,
}

/// Collects the references of every element. Everything errs on the side of
/// too many: all elements sharing an id are targets, and all declarations
/// count, whichever of them wins.
struct References<'a, 'input> {
    doc: &'a Document<'input>,
    ids: HashMap<&'a str, Vec<NodeId>>,
    /// References through properties.
    urls: HashMap<NodeId, Vec<(NodeId, Per)>>,
    /// References whose target takes the element's place or fills it
    /// (`use`, `feImage`, pattern and filter templates).
    links: HashMap<NodeId, Vec<NodeId>>,
    count: usize,
}

impl<'a, 'input> References<'a, 'input> {
    fn targets(&mut self, id: &str) -> Result<Vec<NodeId>> {
        let found = self.ids.get(id).cloned().unwrap_or_default();
        self.count += found.len();
        if self.count > MAX_REFERENCES {
            return Err(too_complex());
        }
        Ok(found)
    }

    fn add_urls(&mut self, node: Node<'a, 'input>, property: &str, value: &str) -> Result<()> {
        let mut ids = Vec::new();
        url_ids(value, |id| ids.push(id.to_owned()));
        for id in ids {
            for target in self.targets(&id)? {
                self.add_url(node, target, Per::property(property));
            }
        }
        Ok(())
    }

    fn add_url(&mut self, node: Node<'a, 'input>, target: NodeId, per: Per) {
        let gradient = self
            .doc
            .get_node(target)
            .is_some_and(|t| matches!(t.tag_name().name(), "linearGradient" | "radialGradient"));
        // Gradients contain no references to follow, and usvg always ignores
        // a resource that refers to itself from inside.
        if !gradient && !node.ancestors().any(|a| a.id() == target) {
            let urls = self.urls.entry(node.id()).or_default();
            if !urls.contains(&(target, per)) {
                urls.push((target, per));
            }
        }
    }

    fn collect(doc: &'a Document<'input>) -> Result<Self> {
        let mut r = References { doc, ids: HashMap::new(), urls: HashMap::new(), links: HashMap::new(), count: 0 };
        let mut elements = 0usize;
        let mut css = Vec::new();
        for node in doc.descendants().filter(Node::is_element) {
            elements += 1;
            for a in node.attributes().filter(|a| a.name() == "id") {
                r.ids.entry(a.value()).or_default().push(node.id());
            }
            if node.tag_name().name() == "style" {
                css.push(node.children().filter(Node::is_text).filter_map(|c| c.text()).collect::<String>());
            }
        }

        for node in doc.descendants().filter(Node::is_element) {
            for a in node.attributes() {
                if a.name() == "href" {
                    // usvg treats <a> as a group; it is not replaced by its target.
                    if node.tag_name().name() != "a" {
                        if let Some(id) = a.value().trim_start().strip_prefix('#') {
                            let id = id.split(' ').next().unwrap_or(id);
                            let targets = r.targets(id)?;
                            r.links.entry(node.id()).or_default().extend(targets);
                        }
                    }
                } else if a.name() == "style" {
                    // Any property: count the references the most expensive way.
                    if a.value().contains("marker") {
                        r.add_urls(node, "marker", a.value())?;
                    } else {
                        for declaration in a.value().split(';') {
                            let property = declaration.split(':').next().unwrap_or("").trim();
                            r.add_urls(node, property, declaration)?;
                        }
                    }
                } else if a.value().contains("url(") {
                    r.add_urls(node, a.name(), a.value())?;
                }
            }
        }

        let mut sheet = simplecss::StyleSheet::new();
        for text in &css {
            sheet.parse_more(text);
        }
        let mut matched = 0usize;
        for rule in &sheet.rules {
            let urls: Vec<_> = rule.declarations.iter().filter(|d| d.value.contains("url(")).collect();
            if urls.is_empty() {
                continue;
            }
            matched = matched.saturating_add(elements);
            if matched > MAX_CSS_MATCHES {
                return Err(too_complex());
            }
            for node in doc.descendants().filter(Node::is_element) {
                if rule.selector.matches(&CssNode(node)) {
                    for d in &urls {
                        r.add_urls(node, d.name, d.value)?;
                    }
                }
            }
        }
        r.inherit()?;
        Ok(r)
    }

    /// A referenced element also inherits `fill`, `stroke` and markers from
    /// its own ancestors, wherever it is referenced from.
    fn inherit(&mut self) -> Result<()> {
        let mut targets: HashSet<NodeId> = self.urls.values().flatten().map(|(t, _)| *t).collect();
        targets.extend(self.links.values().flatten());
        let original = self.urls.clone();
        for target in targets {
            let Some(node) = self.doc.get_node(target) else { continue };
            for ancestor in node.ancestors().skip(1) {
                for &(t, per) in original.get(&ancestor.id()).into_iter().flatten() {
                    if per != Per::Element {
                        self.count += 1;
                        if self.count > MAX_REFERENCES {
                            return Err(too_complex());
                        }
                        self.add_url(node, t, per);
                    }
                }
            }
        }
        Ok(())
    }

    /// Everything the bounds of `node` depend on.
    fn needs(&self, node: Node<'a, 'input>) -> Vec<NodeId> {
        let mut out: Vec<NodeId> = node.children().filter(Node::is_element).map(|c| c.id()).collect();
        out.extend(self.links.get(&node.id()).into_iter().flatten());
        out.extend(self.urls.get(&node.id()).into_iter().flatten().map(|(t, _)| *t));
        out
    }

    fn bounds(&self, node: Node<'a, 'input>, done: &HashMap<NodeId, Bounds>) -> Bounds {
        let get = |id: &NodeId| done.get(id).copied().unwrap_or_default();
        let bytes: usize = node.attributes().map(|a| a.value().len()).sum::<usize>()
            + node.children().filter(Node::is_text).filter_map(|c| c.text()).map(str::len).sum::<usize>();
        // Only these have markers. Every vertex after the first needs at
        // least one byte that is not a digit; the rest covers `line` and
        // short arcs, which become several curves.
        let vertices = if matches!(node.tag_name().name(), "path" | "line" | "polyline" | "polygon") {
            let separators = |a: roxmltree::Attribute| a.value().bytes().filter(|b| !b.is_ascii_digit()).count() as u64;
            4 + node.attributes().filter(|a| matches!(a.name(), "d" | "points")).map(separators).max().unwrap_or(0)
        } else {
            0
        };
        let mut b = Bounds { depth: 0, cost: 1 + bytes as u64 / 256, shapes: 0, vertices };
        let children = node.children().filter(Node::is_element).map(|c| c.id());
        for part in children.chain(self.links.get(&node.id()).into_iter().flatten().copied()) {
            let p = get(&part);
            b.depth = b.depth.max(p.depth);
            b.cost = b.cost.saturating_add(p.cost);
            b.shapes = b.shapes.saturating_add(p.shapes);
            b.vertices = b.vertices.saturating_add(p.vertices);
        }
        b.shapes = b.shapes.max(1);
        let mut deepest = 0;
        for (target, per) in self.urls.get(&node.id()).into_iter().flatten() {
            let t = get(target);
            let times = match per {
                Per::Element => 1,
                Per::Shape => b.shapes,
                Per::Vertex => b.vertices,
            };
            b.cost = b.cost.saturating_add(t.cost.saturating_mul(times));
            deepest = deepest.max(t.depth);
        }
        // An inherited reference may be followed from the deepest shape.
        b.depth = b.depth.saturating_add(deepest).saturating_add(1);
        b
    }
}

/// Refuses an SVG that could become too deep or too large when references
/// are followed. Does not recurse.
pub(crate) fn check(bytes: &[u8]) -> Result<()> {
    check_entities(bytes)?;
    let text = std::str::from_utf8(bytes).map_err(|_| OdfError::invalid("SVG picture is not UTF-8"))?;
    let options = roxmltree::ParsingOptions { allow_dtd: true, nodes_limit: MAX_NODES, ..Default::default() };
    let doc = Document::parse_with_options(text, options).map_err(|e| OdfError::invalid(format!("invalid SVG: {e}")))?;

    // Nesting first: the steps below walk up to the root.
    let mut nesting = 0u32;
    let mut node = doc.root();
    loop {
        if let Some(child) = node.first_child() {
            nesting += 1;
            if nesting > MAX_NESTING {
                return Err(too_complex());
            }
            node = child;
            continue;
        }
        loop {
            if let Some(next) = node.next_sibling() {
                node = next;
                break;
            }
            match node.parent() {
                Some(parent) => {
                    nesting -= 1;
                    node = parent;
                }
                None => return check_references(&doc),
            }
        }
    }
}

fn check_references(doc: &Document) -> Result<()> {
    let refs = References::collect(doc)?;
    let mut state: HashMap<NodeId, State> = HashMap::new();
    let mut done: HashMap<NodeId, Bounds> = HashMap::new();
    let mut stack = vec![doc.root_element().id()];
    while let Some(&id) = stack.last() {
        let Some(node) = doc.get_node(id) else {
            stack.pop();
            continue;
        };
        match state.get(&id).copied().unwrap_or(State::New) {
            State::New => {
                state.insert(id, State::Open);
                for need in refs.needs(node) {
                    match state.get(&need).copied().unwrap_or(State::New) {
                        State::New => stack.push(need),
                        // `Open` elements are exactly those that led here.
                        State::Open => return Err(OdfError::unsupported("SVG pictures with circular references")),
                        State::Done => {}
                    }
                }
            }
            State::Open => {
                let b = refs.bounds(node, &done);
                if b.depth > MAX_DEPTH || b.cost > MAX_COST {
                    return Err(too_complex());
                }
                done.insert(id, b);
                state.insert(id, State::Done);
                stack.pop();
            }
            // Pushed more than once before it was first visited.
            State::Done => {
                stack.pop();
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    const LEAF: &str = "<rect width='9' height='9' fill='red'/>";

    fn svg(body: &str) -> String {
        format!("<svg xmlns='http://www.w3.org/2000/svg' xmlns:xlink='http://www.w3.org/1999/xlink' width='10' height='10'>{body}</svg>")
    }

    fn draw(svg: &str) -> Result<()> {
        with_tree(svg.as_bytes(), None, |tree| {
            let mut p = resvg::tiny_skia::Pixmap::new(10, 10).ok_or_else(too_complex)?;
            resvg::render(tree, resvg::tiny_skia::Transform::identity(), &mut p.as_mut());
            Ok(())
        })
    }

    /// `n` resources, each made by `link(own number, previous number)`.
    fn chain(n: usize, first: &str, link: impl Fn(usize, usize) -> String, last: &str) -> String {
        let links: String = (1..=n).map(|i| link(i, i - 1)).collect();
        svg(&format!("<defs>{first}{links}</defs>{last}"))
    }

    type Case = (&'static str, Box<dyn Fn(usize, usize) -> String>);

    /// Every way to chain references; `k` is how often each link uses the
    /// previous one.
    fn chains(n: usize, k: usize) -> Vec<(&'static str, String)> {
        let many = move |f: &dyn Fn(usize) -> String| (0..k).map(f).collect::<String>();
        let pat = "width='5' height='5' patternUnits='userSpaceOnUse'";
        let mrk = "markerWidth='5' markerHeight='5'";
        let line = "d='M0 0L9 9L3 4' stroke='red'";
        let cases: Vec<Case> = vec![
            ("pattern", Box::new(move |i, p| format!("<pattern id='a{i}' {pat}>{}</pattern>", many(&|x| format!("<rect x='{x}' width='9' height='9' fill='url(#a{p})'/>"))))),
            ("stroke, quoted", Box::new(move |i, p| format!("<pattern id='a{i}' {pat}>{}</pattern>", many(&|x| format!("<rect x='{x}' width='9' height='9' stroke='url( \" #a{p} \" )'/>"))))),
            ("pattern style", Box::new(move |i, p| format!("<pattern id='a{i}' {pat}>{}</pattern>", many(&|x| format!("<rect x='{x}' width='9' height='9' style='opacity:1; fill : url(#a{p})'/>"))))),
            ("pattern css", Box::new(move |i, p| format!("<style>#g{i} > .c{{fill:url(#a{p})}}</style><pattern id='a{i}' {pat}><g id='g{i}'>{}</g></pattern>", many(&|x| format!("<rect class='b c' x='{x}' width='9' height='9'/>"))))),
            ("inherited inside", Box::new(move |i, p| format!("<pattern id='a{i}' {pat}><g fill='url(#a{p})'>{}</g></pattern>", many(&|x| format!("<rect x='{x}' width='9' height='9'/>"))))),
            ("inherited outside", Box::new(move |i, p| format!("<g fill='url(#a{p})'><pattern id='a{i}' {pat}>{}</pattern></g>", many(&|x| format!("<rect x='{x}' width='9' height='9'/>"))))),
            ("template", Box::new(move |i, p| format!("<pattern id='t{i}' {pat}>{}</pattern><pattern id='a{i}' xlink:href='#t{i}'/>", many(&|x| format!("<rect x='{x}' width='9' height='9' fill='url(#a{p})'/>"))))),
            ("marker", Box::new(move |i, p| format!("<marker id='a{i}' {mrk}>{}</marker>", many(&|_| format!("<path {line} marker-mid='url(#a{p})'/>"))))),
            ("marker shorthand", Box::new(move |i, p| format!("<marker id='a{i}' {mrk}>{}</marker>", many(&|_| format!("<path {line} style='marker:url(#a{p})'/>"))))),
            ("mask", Box::new(move |i, p| format!("<mask id='a{i}'>{}</mask>", many(&|x| format!("<rect x='{x}' width='9' height='9' fill='white' mask='url(#a{p})'/>"))))),
            ("clip", Box::new(move |i, p| format!("<clipPath id='a{i}'>{}</clipPath>", many(&|x| format!("<rect x='{x}' width='9' height='9' clip-path='url(#a{p})'/>"))))),
            ("feImage", Box::new(move |i, p| format!("<filter id='f{i}'>{}</filter><rect id='a{i}' width='5' height='5' filter='url(#f{i})'/>", many(&|_| format!("<feImage href='#a{p}'/>"))))),
            ("use", Box::new(move |i, p| format!("<g id='a{i}'>{}</g>", many(&|_| format!("<use href='#a{p}'/>"))))),
        ];
        cases
            .into_iter()
            .map(|(name, link)| {
                let first = format!("<pattern id='a0' {pat}>{LEAF}</pattern>");
                let (first, last) = match name {
                    "marker" | "marker shorthand" => (format!("<marker id='a0' {mrk}>{LEAF}</marker>"), format!("<path {line} marker-mid='url(#a{n})'/>")),
                    "mask" => (format!("<mask id='a0'>{LEAF}</mask>"), format!("<rect width='9' height='9' mask='url(#a{n})'/>")),
                    "clip" => (format!("<clipPath id='a0'>{LEAF}</clipPath>"), format!("<rect width='9' height='9' clip-path='url(#a{n})'/>")),
                    "feImage" | "use" => (format!("<g id='a0'>{LEAF}</g>"), format!("<use href='#a{n}'/>")),
                    _ => (first, format!("<rect width='9' height='9' fill='url(#a{n})'/>")),
                };
                (name, chain(n, &first, link, &last))
            })
            .collect()
    }

    #[test]
    fn long_reference_chains_are_refused() {
        for (name, picture) in chains(3000, 1) {
            assert!(check(picture.as_bytes()).is_err(), "{name}");
            assert!(draw(&picture).is_err(), "{name}");
        }
    }

    #[test]
    fn multiplying_references_are_refused() {
        for (name, picture) in chains(9, 10) {
            assert!(picture.len() < 20_000, "{name}");
            assert!(check(picture.as_bytes()).is_err(), "{name}");
        }
    }

    #[test]
    fn ordinary_references_are_drawn() {
        for (name, picture) in chains(4, 2) {
            // Nested markers multiply with every vertex.
            let picture = if name.starts_with("marker") { chains(2, 1).into_iter().find(|c| c.0 == name).expect("case").1 } else { picture };
            assert!(draw(&picture).is_ok(), "{name}: {:?}", draw(&picture));
        }
    }

    /// The stack suffices for the deepest pictures that are accepted.
    #[test]
    fn the_deepest_accepted_pictures_do_not_overflow() {
        for kind in 0..chains(1, 1).len() {
            let (mut low, mut high) = (1, 1200);
            while high - low > 1 {
                let middle = (low + high) / 2;
                let (_, picture) = chains(middle, 1).swap_remove(kind);
                if check(picture.as_bytes()).is_ok() {
                    low = middle;
                } else {
                    high = middle;
                }
            }
            let (name, picture) = chains(low, 1).swap_remove(kind);
            assert!(low >= if name.starts_with("marker") { 3 } else { 100 }, "{name}: only {low} links are accepted");
            let _ = draw(&picture); // usvg may refuse it; it must not crash
        }
        let deep = |open: &str, close: &str, n| format!("{}{LEAF}{}", open.repeat(n), close.repeat(n));
        assert!(draw(&svg(&deep("<g opacity='.5'>", "</g>", 250))).is_ok());
        assert!(draw(&svg(&deep("<g opacity='.5'>", "</g>", 300))).is_err());
        assert!(draw(&svg(&deep("<g>", "</g>", 200_000))).is_err());
        assert!(draw(&svg(&format!("<text>{}</text>", deep("<tspan>", "</tspan>", 20_000)))).is_err());
    }

    #[test]
    fn long_paths_with_markers_count_every_vertex() {
        let marker = |inner: &str| format!("<marker id='m' markerWidth='5' markerHeight='5'>{inner}</marker>");
        let path = |n: usize| format!("<path d='M0 0{}' stroke='red' marker-mid='url(#m)'/>", " 1 1".repeat(n));
        // A line chart with a symbol on each of 5000 points is fine.
        assert!(check(svg(&(marker(LEAF) + &path(5000))).as_bytes()).is_ok());
        assert!(check(svg(&(marker(&LEAF.repeat(1000)) + &path(5000))).as_bytes()).is_err());
    }

    #[test]
    fn loops_are_refused_or_ignored_but_never_followed() {
        // A resource used inside itself (here through a common CSS rule) is
        // ignored by usvg.
        let own = svg(&format!("<style>path{{marker-end:url(#m)}}</style><marker id='m'><path d='M0 0L1 1'/></marker><path d='M0 0L9 9' stroke='red'/>{LEAF}"));
        assert!(draw(&own).is_ok());
        for body in [
            "<pattern id='a' width='1' height='1'><rect width='9' height='9' fill='url(#b)'/></pattern><pattern id='b' width='1' height='1'><rect width='9' height='9' fill='url(#a)'/></pattern>",
            "<g id='a'><use href='#b'/></g><g id='b'><use href='#a'/></g>",
            "<g id='a'><use href='#a'/></g>",
        ] {
            assert!(check(svg(body).as_bytes()).is_err(), "{body}");
        }
        // Hyperlinks are not followed.
        assert!(check(svg(&format!("<g id='top'><a xlink:href='#top'>{LEAF}</a></g>")).as_bytes()).is_ok());
    }

    #[test]
    fn every_element_with_an_id_is_a_possible_target() {
        // usvg uses the first one for `use` and the last one for `url()`.
        let big = format!("<g id='a'>{}</g>", LEAF.repeat(2000));
        let uses = "<use href='#a'/>".repeat(1000);
        for body in [format!("{big}<g id='a'/>{uses}"), format!("<g id='a'/>{big}{uses}")] {
            assert!(check(svg(&body).as_bytes()).is_err());
        }
    }

    #[test]
    fn urls_are_read_like_svgtypes_does() {
        let ids = |text: &str| {
            let mut out = Vec::new();
            url_ids(text, |id| out.push(id.to_owned()));
            out
        };
        assert_eq!(ids("url(#a) url( '#b)c' ) url(\" #d \")"), ["a", "b)c", "d"]);
        assert_eq!(ids("fill:url(#é);x url(file.svg) url("), ["é"]);
    }

    #[test]
    fn pictures_in_pictures_and_files_are_not_loaded() {
        let dir = std::env::temp_dir().join(format!("akshara-svg-{}", std::process::id()));
        std::fs::create_dir_all(&dir).expect("mkdir");
        let file = dir.join("outside.svg");
        std::fs::write(&file, svg(LEAF)).expect("write");
        let nested = svg(LEAF).replace('#', "%23").replace('<', "%3C").replace('>', "%3E");
        for href in [file.to_string_lossy().into_owned(), format!("data:image/svg+xml;utf8,{nested}")] {
            let picture = svg(&format!("<image width='9' height='9' href=\"{href}\"/>"));
            let empty = with_tree(picture.as_bytes(), None, |tree| Ok(!tree.root().has_children())).expect("parses");
            assert!(empty, "{href}");
        }
        std::fs::remove_dir_all(&dir).expect("cleanup");
    }

    #[test]
    fn entities_are_refused() {
        assert!(check(b"<!DOCTYPE svg [<!ENTITY a 'b'>]><svg xmlns='http://www.w3.org/2000/svg'/>").is_err());
    }
}
