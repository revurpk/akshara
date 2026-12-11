# User guide

## Getting around

- **Home** lists the five applications (Writer, Calc, Impress, Draw and Math), *Open…* and recent documents. Change
  the interface language with the chips at the top (shown in each language's
  own script) or with the translate button (文A) in the title bar. Your choice
  is remembered.
- Every open document is a **tab**. A dot (•) marks unsaved changes. Close a
  tab with its × button, the middle mouse button, or Ctrl+W.
- **Save** (Ctrl+S) writes the native format (`.odt`, `.ods`, `.odp`, `.odg`, `.odf`).
  **Save as / export** (Ctrl+Shift+S) can also save as a Word document
  (`.docx`) or Excel workbook (`.xlsx`), and export plain text, HTML,
  Markdown, CSV, TSV or MathML. After saving as Word or Excel, Ctrl+S keeps
  saving in that format.
- The built-in **file browser** works the same on every platform. It shows
  only documents Akshara can open, has quick links to Documents, Home and
  Desktop, and can create folders.
- **Microsoft Word and Excel files** (`.docx`, `.xlsx`, and the macro and
  template variants `.docm`, `.dotx`, `.xlsm`, `.xltx`) open in Writer and
  Calc. They are imported: the tab shows the file's name, and the first
  *Save* asks where to save it (as OpenDocument by default, `report.docx`
  becomes `report.odt`, or choose *Word document* / *Excel workbook* to
  save it back in Office format). The original is only replaced if you
  choose it yourself, because anything Akshara does not import (images,
  charts, comments...) would be lost from it. Macros are never run. Old binary
  `.doc` and `.xls` files and password protected Office files cannot be
  opened: save them as `.docx` / `.xlsx` without a password in Office
  first.

  Word: text and its formatting, styles (headings, title, quotations),
  lists, tables, links, page breaks, page numbers, text boxes, the page
  size and margin, and the header and footer come across. Excel: sheets,
  values, formulas, styles, number formats, column widths, print ranges,
  title rows and the page setup. Images, charts, comments, footnotes,
  merged cells (their content is kept in the first cell) and conditional
  formatting are not imported, and an Excel formula Akshara does not know
  keeps its last calculated value.
- The **Appearance** button (sun/moon icon) in the title bar chooses:
  - **Theme:** system (the default), light or dark.
  - **Look and feel:** *Native* (the default) or *Material Design*.

### Native look and feel

By default Akshara looks like the system it runs on:

| System | Native look |
|---|---|
| Windows | Fluent style: Segoe UI, Windows blue accent, square-ish 4 px corners, Windows button order (*Save · Don't save · Cancel*) |
| macOS, iOS | Apple style: San Francisco font, system blue, Cupertino alerts and page transitions |
| Linux | GNOME/Adwaita style: the desktop's font (Adwaita Sans, Cantarell or Ubuntu), GNOME blue, rounded flat surfaces |
| Android | Material 3, Android's own design, with Roboto |

None of the native looks draw Material ink ripples, except Android's. *Material
Design* gives the same saffron-coloured Material look on every device
instead. Either way, Indian scripts in the interface still use the bundled
Noto fonts, and documents are unaffected: pages, cells and formulas look
the same everywhere.

## Typing in Indian languages

Akshara bundles fonts for every supported script, so text displays correctly
on any device. To *type*, use your system's keyboard layouts. All of these
are built in and free:

| System | How to add an Indian keyboard |
|---|---|
| Windows 10/11 | Settings → Time & language → Language & region → add Hindi, Tamil, … → Keyboard (*Phonetic* or *INSCRIPT*). Switch with Win+Space. |
| macOS | System Settings → Keyboard → Text Input → Edit → + → e.g. Hindi – Transliteration. Switch with Ctrl+Space. |
| Linux | Settings → Keyboard → Input Sources → add e.g. *Hindi (Bolnagri)* or *Tamil (InScript)*; for transliteration install IBus with `m17n` (*hi-itrans*, *ta-itrans*…). |
| Android | Gboard → Settings → Languages → Add keyboard → choose language and *transliteration* or native layout. |
| iOS | Settings → General → Keyboard → Keyboards → Add New Keyboard. |

Sanskrit uses Devanagari: any Hindi or Marathi keyboard works.

### Built-in transliteration (no keyboard setup needed)

Akshara can also convert Roman letters as you type, using the scheme of
[teltools](https://github.com/revurpk/teltools) (RTS / ITRANS style). Click
the **abc** button in the title bar and pick a script: Devanagari (Hindi,
Sanskrit, Marathi), Telugu, Tamil, Kannada, Malayalam, Odia or Bengali. The
button then shows, for example, **a→అ**. **Ctrl+Shift+K** turns it on and off
(⌘⇧K on a Mac). The button's menu has a **Typing guide** with every key and a
box to try it out.

| You type | Telugu | Devanagari | Tamil |
|---|---|---|---|
| `namastE` | నమస్తే | नमस्ते | நமஸ்தே |
| `satyamEva jayatE` | సత్యమేవ జయతే | सत्यमेव जयते | ஸத்யமேவ ஜயதே |
| `kR^iShNa` | కృష్ణ | कृष्ण | க்ருஷ்ண |
| `vaNakkam` | వణక్కమ్ | वणक्कम् | வணக்கம் |

How it works:

- **Case matters:** `t` త/त, `T` ట/ट; `s` స, `S` or `sh` శ, `Sh` ష;
  `A`/`aa`, `I`/`ii`, `U`/`uu`, `E`/`ee` and `O`/`oo` are long vowels;
  `M` is anusvara (ం), `H` visarga (ః), `.N` candrabindu, `|` and `||` dandas,
  and `\om` is ॐ.
- **Consonants are bare unless a vowel follows:** `ram` → రమ్ / रम्, while
  `rAma` → రామ / राम. So type the final `a` (`kamala`).
- **e and o:** in Telugu, Tamil, Kannada and Malayalam, `e`/`o` are short and
  `E`/`O` long. Hindi, Sanskrit, Odia and Bengali have only one e and one o,
  so both give ए/ओ. Use `^e`/`^o` for ऍ/ऑ, as in `D^okTara` → डॉक्टर.
- **Scripts that lack a letter** use the nearest one. Tamil has no aspirated
  or voiced stops, so `kha`, `ga` and `gha` are all க (`bhArata` →
  பாரத), and `M` becomes ம். Bengali writes `va` as ব. Telugu-only ౘ/ౙ become
  च/ज elsewhere.
- **Digits stay 0-9** so numbers keep working in Calc; switch on *Native
  digits* in the menu for ౧౨౩ / १२३.
- A word is finished by Space or punctuation. **Backspace** removes the last
  Roman letter of the word you are typing (ఖ → ఖ్ → క్). Moving the caret
  starts a new word.
- In **Calc formulas** and in **Math**, only text between double quotes is
  converted, so function names and StarMath commands stay Latin
  (`=LEN("rAma")`, `"vargamUlaM" = sqrt{x}`).
- Quotation marks (`'` and `"`) stay quotation marks while typing; in the
  teltools scheme they are Vedic accent keys, which **Convert text**
  applies.

**Convert text** (⇄ in the Writer and Calc toolbars) converts the selection
as one undo step. In Writer, it is also in the menu of a selection (right
click, or a long press), converts the whole paragraph if nothing is selected,
and keeps the formatting: bold, colours, sizes and links stay where they
were, and the converted text stays selected. Page numbers and other fields
are left alone, and so is text in other scripts, such as English, when one
Indic script becomes another. In Calc, it converts every text cell of the
selection.

- *Roman letters → script*: the same conversion as typing.
- *Convert script to …*: any supported Indic script to another (for example
  a Telugu stotram to Devanagari or Kannada).
- *Romanize (IAST)*: सत्यमेव जयते → *satyameva jayate*.
- *IAST → script*: *kṛṣṇaṁ vande* → कृष्णं वन्दे. This converts all
  Roman letters, also English words, so select only the IAST.

Each formatted part is converted on its own: a word whose letters have
different formatting may not be converted as a whole.

Transliteration happens on your device; nothing is sent anywhere.

## Writer

Each paragraph is edited directly on the page. A new or opened document
starts with the cursor at its beginning, and returning to its tab puts the
cursor back where it was.

| Action | How |
|---|---|
| New paragraph / line break | Enter / Shift+Enter |
| Move the cursor | arrow keys move through the whole document: Up and Down keep the column across paragraphs and stay in a table's column, Left and Right continue into the next paragraph |
| Line start / end | Home / End |
| Screen up / down | Page Up / Page Down |
| Document start / end | Ctrl+Home / Ctrl+End |
| Previous / next paragraph | Ctrl+Up / Ctrl+Down |
| Word left / right | Ctrl+Left / Ctrl+Right |
| Place the cursor | click the text, or click the page beside, between or below lines to go to the nearest line |
| Select | drag with the mouse (also from the margin, and past the window's edge to scroll), Shift+click, or Shift with any key that moves the cursor; double-click a word, triple-click a paragraph, and drag to go on by words or paragraphs |
| Select everything | Ctrl+A (in a header or footer: all of that) |
| Replace or delete a selection | type, paste, Enter, Backspace or Delete; pictures, page breaks and whole tables inside it go too, while a table it only starts or ends in keeps its cells |
| Cut / copy / paste | Ctrl+X / Ctrl+C / Ctrl+V, or right-click. Formatting, tables and pictures are kept in and between Akshara documents; other programs get, and give, plain text, whose lines become paragraphs |
| Paste without formatting | Ctrl+Shift+V |
| Join with next paragraph | Delete at the end |
| Join with previous paragraph | Backspace at the start (on a list item or quote, the first Backspace turns it back into body text) |
| Bold / italic / underline | Ctrl+B / Ctrl+I / Ctrl+U, or the toolbar |
| Superscript / subscript | Ctrl+Shift+P / Ctrl+Shift+B, or the toolbar |
| Strike-through, monospace, colours, highlight, size, link | toolbar |
| Font | the font button (**A**): the bundled Noto fonts (serif, sans, mono and every supported Indian script); *Automatic* gives the text back its page's font |
| Fonts and colours for more than the selection | font button → *Fonts and colours…* (or *Page ▾*): choose the font and text colour for the *selected text*, *whole paragraphs*, *pages with the current page style* or the *whole document*. On a computer, *Other font…* takes the name of any installed font. Text without a font or colour of its own takes its page style's, and the page style the document's |
| Page styles | *Page ▾* → *Page styles…*: named styles with their own font, text colour and page colour (for a cover page, a chapter opener or a coloured insert). *Use for this page* gives the page with the caret, and the pages after it, the style; *Start a new page with this style* inserts a page break. Saved in `.odt` files; Word files get the fonts and colours on the text, and the first page's colour for the whole document |
| Paragraph style | the style menu: body text, title, headings 1–6, quotation, preformatted |
| Lists | bullet / numbered buttons; Tab and Shift+Tab change the level |
| Indent | the indent buttons move body text in half-inch steps (Tab in body text types a tab) |
| Alignment | left, centre, right, justify |
| Tables | *Insert table* (e.g. `3 x 4`); Tab moves to the next cell and adds a row at the end; right-click or long-press a cell for row and column commands |
| Page break | *Insert page break*; each page is shown as its own sheet |
| Page size, orientation, margins | *Page ▾* menu → *Page setup…* (A4, A5, A3, Letter, Legal, envelopes, index cards, or custom) |
| Header and footer | *Page ▾* → *Header* / *Footer*; type on the first page, other pages show a copy (click it to edit) |
| Page numbers | *Page ▾* → *Insert page number* / *Insert page count* (fields, shaded grey on screen) |
| Letterhead | *Page ▾* → *Letterhead…*: your name, address and contact details become the header and footer |
| Envelope | **+** → *Envelope…* (or *Page ▾* → *New envelope…*): pick DL, C6, C5, C4 or #10, type the addresses; opens as a new document |
| Labels | **+** → *Labels…* (or *Page ▾* → *New labels…*): pick an Avery sheet (L7160, L7163, L7173, L7651, 5160, 5163, 5167); the same text on every label, or one label per entry separated by blank lines |
| Index cards | **+** → *Index cards…* (or *Page ▾* → *New index cards…*): 3 × 5, 4 × 6, 5 × 8 in or A7, one card per page |
| Print | Ctrl+P or the printer button: a preview, then your system's print dialog |
| PDF | *Page ▾* → *Export as PDF…*, or *Export as PDF* in the print preview |
| Find & replace | Ctrl+F |
| Undo / redo | Ctrl+Z / Ctrl+Y (typing in one paragraph is undone as one step) |
| Picture | the picture button → *Picture…* (PNG, JPEG, GIF, WebP, BMP or SVG); it goes after the current paragraph |
| Diagram | the picture button → *Diagram (Mermaid)…*: type Mermaid, see the drawing live (see [Diagrams](#diagrams-mermaid)) |
| Drawing | the picture button → *Drawing*: a canvas for shapes, lines, text boxes, pictures and diagrams, edited like a Draw page |
| Size, position, alternative text | click a picture, diagram or drawing: drag the corner handle to resize, use the bar above the page to align it or edit it; double-click a diagram to edit its source, a picture for its alternative text; Delete removes it |

The status bar shows word, character and paragraph counts, voice input,
the AI chat button and zoom. Links
can only use `http`, `https` or `mailto`.

**Pictures and diagrams in files.** In `.odt` files, pictures are stored as
they are, diagrams as SVG pictures whose description holds the Mermaid
source, and drawings as embedded OpenDocument drawings, so OpenOffice and
LibreOffice show and edit them. In Word files, diagrams and drawings become
SVG pictures (with a PNG copy for older Word versions); a diagram keeps its
source and is editable again when the file is reopened in Akshara, a drawing
stays a picture. HTML export embeds everything; Markdown export writes
diagrams as ```` ```mermaid ```` code blocks.

**Printing.** Pages are drawn by Akshara itself, so every script prints
exactly as on screen. *Print…* in the preview opens your system's print
dialog, with its printers, copies, page range and printer preferences;
the document's paper size and orientation are preselected. On Windows the
pages go straight to the printer at its resolution (up to 300 dpi); on
Linux (GTK's print dialog) and macOS (the standard print panel) a 200 dpi
PDF goes to the chosen printer. Phones and tablets offer PDF export. Pages break only at page
breaks and where the text no longer fits, between paragraphs and table
rows; a single paragraph taller than a page is cut off. Label sheets print
at the exact label positions: check "actual size" (no scaling) in the
printer settings.

**Superscript and subscript.** Digits, `+ − = ( )` and a few letters are
drawn with the font's raised and lowered glyphs. Other characters are only
drawn smaller on screen; files and printouts in other programs show them
raised as usual.

## Calc

| Action | How |
|---|---|
| Enter data | Select a cell and type; Enter moves down, Tab moves right, Esc cancels. F2 or double-click edits the existing content. |
| Formula bar | Shows the formula of the current cell; edit and press Enter. |
| Go to a cell | Type `B7` or `A1:C10` in the box at the left of the formula bar. |
| Select | click and drag, Shift+click, Shift+arrows, Ctrl+A; click row or column headers |
| Move | arrows, Page Up/Down, Home, Ctrl+Home, Ctrl+End, Ctrl+arrows |
| Copy / cut / paste | Ctrl+C / Ctrl+X / Ctrl+V (tab-separated text, so it also works with other spreadsheets) |
| Clear | Delete |
| Formatting | bold, italic, underline, colours, alignment, number format menu |
| Column width | drag the border between column headers |
| AutoSum / insert function | Σ button / function list |
| Sort, fill down / right | toolbar (sort uses the current column) |
| Rows and columns | insert or delete from the toolbar or the right-click menu; formulas everywhere are adjusted |
| Sheets | + adds a sheet; right-click a sheet tab to rename or delete it |
| Page setup | *Page setup…* button: paper size, landscape, margin, scale (10–400 %) or *Fit columns to page width*, grid lines, and the header (sheet name) and footer (page number). Saved in the `.ods` file and used for all sheets. |
| Print range, title rows | *Print range…* button (per sheet): the range to print (e.g. `A1:F40`; empty prints the used area) and the rows repeated at the top of every page (e.g. `1` or `1:2`); *Use selection* fills either from the selected cells. Both follow inserted and deleted rows and columns, and are saved in the `.ods` file. |
| Print / PDF | Ctrl+P or the printer button: every non-empty sheet (or its print range), laid out by the page setup; columns that do not fit continue on the next pages, with the title rows on each. Then your system's print dialog, or *Export as PDF*. |

**What you type is recognised automatically:**

| You type | Becomes |
|---|---|
| `1234.5`, `-7`, `1e6` | number |
| `1,00,000` | number with Indian grouping (`1,00,000`) |
| `₹2,50,000` | rupee amount (`₹2,50,000.00`); `$`, `€`, `£`, `¥` also work |
| `12.5%` | 0.125 shown as a percentage |
| `15-08-2026`, `15/08/2026` | date, day first (DD-MM-YYYY) |
| `2026-08-15` | ISO date |
| `18:30` | time |
| `TRUE`, `FALSE` | logical value |
| `=A1*2` | formula |
| `'007` | text, kept exactly as typed |

**Number formats:** General, fixed decimals, thousands (`1,234.00`), **Indian
lakh/crore** (`12,34,567.00`), percent, currency (₹ uses Indian grouping),
scientific, DD-MM-YYYY or ISO dates, time, date and time, and text.

**Formulas:** use `;` or `,` between arguments. You can refer to other sheets
as `Sheet2.A1` or `'My sheet'.A1`; `$A$1` makes a reference absolute when
copying or filling. Errors use OpenOffice's codes: `#DIV/0!`, `#VALUE!`,
`#REF!`, `#NAME?`, `#N/A`, `#NUM!`, `Err:504` (wrong number of arguments),
`Err:509` (syntax error) and `Err:522` (circular reference).

**Functions (131):** ABS, ACOS, AND, ASIN, ATAN, ATAN2, AVERAGE, AVERAGEIF,
CEILING, CHAR, CHOOSE, CODE, COLUMN, COLUMNS, COMBIN, CONCAT, CONCATENATE, COS,
COSH, COUNT, COUNTA, COUNTBLANK, COUNTIF, DATE, DAY, DAYS, DEGREES, EDATE,
EOMONTH, EVEN, EXACT, EXP, FACT, FALSE, FIND, FLOOR, FV, GCD, GEOMEAN, HLOOKUP,
HOUR, IF, IFERROR, IFNA, INDEX, INT, ISBLANK, ISERR, ISERROR, ISEVEN, ISLOGICAL,
ISNA, ISNONTEXT, ISNUMBER, ISODD, ISTEXT, LARGE, LCM, LEFT, LEN, LN, LOG, LOG10,
LOWER, MATCH, MAX, MEDIAN, MID, MIN, MINUTE, MOD, MODE, MONTH, N, NA, NOT, NOW,
NPV, ODD, OR, PI, PMT, POWER, PRODUCT, PROPER, PV, QUOTIENT, RADIANS, RAND,
RANDBETWEEN, RANK, REPLACE, REPT, RIGHT, ROUND, ROUNDDOWN, ROUNDUP, ROW, ROWS,
SEARCH, SECOND, SIGN, SIN, SINH, SMALL, SQRT, STDEV, STDEVP, SUBSTITUTE, SUM,
SUMIF, SUMPRODUCT, SUMSQ, T, TAN, TANH, TEXT, TEXTJOIN, TIME, TODAY, TRIM, TRUE,
TRUNC, UPPER, VALUE, VAR, VARP, VLOOKUP, WEEKDAY, XOR, YEAR.

`SUMIF`, `COUNTIF`, `AVERAGEIF`, `MATCH` and `VLOOKUP` accept criteria such
as `">=10"` and the wildcards `*` and `?`. Text comparison ignores case.

## Impress

Presentations are made of slides. The left pane shows all slides: click one
to edit it, drag it to reorder, right-click (long-press) to duplicate,
rename, move or delete it.

| Action | How |
|---|---|
| New slide | the **+** button: title slide, title and content, two columns, title only, or blank |
| Type a title or bullet points | double-click a placeholder ("Click to add title"), or select it and press Enter or F2; Escape ends typing |
| Shapes | pick a tool (rectangle, rounded rectangle, ellipse, triangle, diamond, line, arrow, text box) and drag on the slide, or click for the default size; Shift keeps squares and circles, and snaps lines to 45° |
| Pictures and diagrams | the picture and diagram buttons |
| Select | click; Shift+click adds; drag on an empty area selects everything inside; Ctrl+A selects all |
| Move and resize | drag a shape; drag a handle to resize (pictures keep their proportions at the corners; Shift does it for any shape); arrow keys nudge by 1 pt, Shift+arrows by 10 pt |
| Format | fill and line colour, line width, dashes, arrowheads, font size, bold, italic, underline, text colour, alignment, bullets |
| Arrange | *Arrange* menu or right-click: bring to front, forward, backward, to back; rotate by 90° |
| Copy, cut, paste, duplicate | Ctrl+C, Ctrl+X, Ctrl+V, Ctrl+D (also between slides, presentations, drawings and Writer drawings) |
| Background | the background button colours the current slide |
| Speaker notes | the box below the slide |
| Slide size | 16:9, 4:3, 16:10 or a paper size; contents are scaled with it |
| Slide show | F5 (from the start), Shift+F5 (from the current slide), or the play button; click, Space, Enter or the arrow keys go forward, Backspace and the arrow keys go back, Escape ends |
| Print, PDF | Ctrl+P: one slide per page |
| Export a slide | *Save as* → SVG or PNG picture (the current slide) |
| Undo / redo | Ctrl+Z / Ctrl+Y |

Presentations are saved as OpenDocument Presentation (`.odp`), which
OpenOffice and LibreOffice open. When an `.odp` made elsewhere is opened,
the decorations of its master slides are copied onto each slide.

## Draw

Draw edits pages of vector graphics with the same tools as Impress: shapes,
lines and arrows, text boxes, pictures and diagrams. Pages are listed on the
left; *Page setup…* chooses the paper size and orientation. Drawings are
saved as OpenDocument Graphics (`.odg`), print one page per sheet, and each
page can be exported as an SVG or PNG picture.

## Diagrams (Mermaid)

Diagrams are written in the [Mermaid](https://mermaid.js.org) language and
drawn by Akshara itself, offline. The editor shows the source and a live
preview side by side, lists problems with their line numbers, and offers an
example of each diagram type to start from.

| Type | Starts with | Supported |
|---|---|---|
| Flowchart | `flowchart TD` or `graph LR` (TD, TB, BT, LR, RL) | all node shapes (`[ ]`, `( )`, `([ ])`, `[[ ]]`, `[( )]`, `(( ))`, `((( )))`, `> ]`, `{ }`, `{{ }}`, `[/ /]`, `[\ \]`, `[/ \]`, `[\ /]`), links `-->` `---` `-.->` `==>` `--o` `--x` `<-->` `~~~`, longer links, labels (`-->|text|` and `-- text -->`), chains (`A --> B --> C`), `&`, subgraphs, `style`, `classDef`, `class`, `:::`, `<br>` |
| Sequence diagram | `sequenceDiagram` | participants and actors, aliases, all arrow types, self messages, activations (`+`/`-`, `activate`), notes, `autonumber`, `loop` `alt` `else` `opt` `par` `and` `critical` `break` `rect`, `title` |
| Class diagram | `classDiagram` | classes with members, `class X { }`, generics (`List~int~`), stereotypes, all relation types with labels and cardinalities, notes, `direction` |
| State diagram | `stateDiagram-v2` | `[*]`, transitions with labels, descriptions, `state "…" as X`, composite states, `<<choice>>`, `<<fork>>` / `<<join>>`, notes, `direction` |
| Pie chart | `pie` | `title`, `showData`, `"Label" : value` |

Indian-language labels work like any other text. Other Mermaid diagram
types (Gantt, ER, mind maps, journeys…) show a message instead of a drawing,
and icons (`fa:fa-…`) are left out.

## Voice input

Click the microphone in Writer's status bar, at the bottom right (or in
the AI chat box), speak, and click it again: the recognised text is typed at the cursor.
The ring around the microphone shows the input level; click the spinner to
cancel while the speech is being recognised.

- **Languages:** English, Telugu, Hindi and Sanskrit. The small label next
  to the microphone (EN, తె, हि, सं or A) picks the language; *A* detects
  which of the four you are speaking. Choosing the language yourself is more
  reliable for short phrases.
- **Speech model:** recognition happens on your computer, and nothing is
  sent anywhere. The first time, Akshara asks for a Whisper model file in
  the whisper.cpp format, which you download once from
  [huggingface.co/ggerganov/whisper.cpp](https://huggingface.co/ggerganov/whisper.cpp):

  | File | Size | Notes |
  |---|---|---|
  | `ggml-base.bin` / `ggml-base-q5_1.bin` | 148 / 60 MB | fast; good English and Hindi |
  | `ggml-small-q5_1.bin` | 190 MB | recommended for Telugu and Hindi |
  | `ggml-medium-q5_0.bin` | 540 MB | most accurate; slower |

  Models with `.en` in the name understand only English. Sanskrit is
  recognised less accurately than the other three by every Whisper model.
- **Settings:** *Voice and AI settings…* (in the language menu next to the
  microphone, or the chat panel's ⚙ button) shows the model and its
  language, and lets you choose another file.
- Voice input with Whisper works on Windows, macOS and Linux. On macOS the
  system asks for permission to use the microphone the first time.
- **System speech recognition:** where the operating system has its own
  recogniser that works offline, *Voice and AI settings…* also offers a
  **Speech engine** choice. *System speech recognition* needs no model file
  and also works on phones and tablets. Akshara uses it only in on-device
  mode, so nothing is sent anywhere, and the settings list the languages it
  can recognise offline (often only English and Hindi):
  - **macOS and iOS:** Apple's on-device dictation. Download more languages
    in the system's Keyboard → Dictation settings. The first time, the
    system asks for permission to use speech recognition and the microphone.
  - **Android 12 and later:** the phone's on-device recogniser. Install
    offline languages in the system's speech recognition settings. It stops
    by itself when you pause.
  - **Windows:** the recogniser of Windows Speech Recognition (installed
    with a language's *Speech* feature, for example English).
  - **Linux** has no system recogniser, so the choice is not shown there.

## AI chat

The AI chat drafts documents with an AI model that runs **on your own
computer** in [Ollama](https://ollama.com). Akshara only ever connects to
Ollama on the same computer (`127.0.0.1`), never to the internet, and the
chat is off until you turn it on.

1. Install Ollama and download a model, for example `ollama pull llama3.2`
   (3 GB) or `ollama pull qwen2.5:7b` (5 GB, better with Indian languages).
2. Open the chat with the ✨ button (in the title bar, or in Writer's
   status bar to keep it beside your document), choose *Set up AI chat…*, turn
   on *Use Ollama on this computer* and pick the model.
3. Ask for what you need: "Write a letter to the bank asking to update my
   address", "తెలుగులో పాఠశాల వార్షికోత్సవ ఆహ్వాన పత్రం రాయి", "A project plan
   with a flowchart". Press Enter to send and Shift+Enter for a new line;
   the microphone dictates into the message box.
4. Under each answer, **New document** opens it as a formatted Writer
   document (headings, lists, tables, bold and italic, Mermaid diagrams),
   and **Insert into document** adds it after the current paragraph of the
   open document (one undo step). **Copy** copies the text.

**Give the model files** by writing `@` and a file name in the message:
"Summarise @report.odt", "Compare @plan.docx and @"my old plan.odt"". Names
with spaces need quotes.

- While you type a name, matching files and folders are listed: choose one
  with the arrow keys and Enter (or Tab), or click it; Esc hides the list.
  The paper clip picks any file.
- A name can be a full path, start with `~/` (your home folder), or be
  looked up in the folder of the open document, then in Documents, then in
  your home folder. Network paths (`\\server\…`) cannot be used on Windows.
  If a file is not found, the message is not sent, so you can correct it.
- The file is read as saved, when you send the message. Save the open
  document first if the model should see your latest changes.

| File | What the model gets |
|---|---|
| Documents, spreadsheets, presentations, drawings and formulas Akshara can open, and `.pptx` | Their text (tables as Markdown, sheets as CSV with the results of formulas); no pictures |
| Any text file (`.txt`, `.md`, `.csv`, program code…) | The text |
| PDF | The text, [page by page](#pdf-files-and-scans). A model that can see reads scanned pages first. `@book.pdf#3-7` gives only pages 3 to 7, `@book.pdf#5` only page 5. `@book.pdf:image` or `@book.pdf#5:image` sends pictures of the pages (at most 20) instead, to show layout, charts and formulas |
| Pictures: PNG, JPEG, GIF, WebP, BMP, SVG (HEIC where the system can read it) | The picture, at most 1536 pixels wide or high, if the model can see (for example `gemma3`) |
| Audio: WAV, MP3, M4A, OGG, FLAC and others | The sound, if the model can hear. Otherwise a transcript by the Whisper model you chose for [voice input](#voice-input), in its languages. Needs `ffmpeg`, except for PCM WAV files, and MP3 if the model can hear |
| Video: MP4, MOV, MKV, WebM, AVI and others | Ollama has no video input, so the model gets 8 still pictures spread over the video (if it can see) and the sound, like audio. What happens between the pictures is missed. Needs `ffmpeg` |

Under your message you see what was sent of a PDF, audio or video file. Page
pictures need much more of the context than text (often a thousand tokens or
more each), and the text of a long file may not fit either, so choose the
pages you need and set a large enough context size. All chosen pages go to the
model in one message.

Other files, such as archives and programs, cannot be read. Akshara does not
include `ffmpeg`, but uses it if it is installed and on the `PATH`, for
example with `sudo apt install ffmpeg`. It
cannot be used on phones, nor by a macOS app that is
[sandboxed](installing.md#macos), as the one in the disk image is not. Long recordings take a while;
**Stop** cancels reading and keeps your message.

Limits: 20 files per message, 1 MB of text per file (not for PDF), 512 MB per PDF file and
20 of its pages as pictures, 20 MB per picture or
sound sent to the model (about 10 minutes of converted sound), 60 minutes of
audio or video, and in one chat together 4 MB of text and about 24 MB of
pictures and sound. Later messages of a chat send its files again, so
the model still knows them.

**Model parameters** (the head button under the message box, or in *Voice
and AI settings…*) apply to all chats. Leave a field empty to use the
default of the model:

- **Thinking:** off, on, or a level for models that have them (such as
  `gpt-oss`). Not used for models that cannot think. Click *Thinking* above an
  answer to read the model's thoughts.
- **Temperature:** lower is more predictable, higher more creative.
- **Context size:** how many tokens (about ¾ of an English word each; more
  are needed for Indian languages) the model can take in. Larger sizes need
  more memory, and changing it loads the model again.
- **Longest answer, Top P, Top K, Repeat penalty** and **Seed** (the same
  seed gives the same answer to the same message).

**Context used**, under the message box, shows how much of the context the
chat filled as of its last answer, with that answer. It turns red from 90%. When the
context is full, Ollama leaves out the oldest messages *without saying so*,
after which the number can also go down. It would also leave out parts of
long files, and models make up what they did not get. So if a chat with files
does not fit, it is not answered: your message comes back, and you can choose
fewer pages, set a larger context size, start a new chat or, for PDF files, use
[**Summarise**](#summaries-of-pdf-files). This needs Ollama 0.12.6 or newer; older
versions still leave parts out. A very long answer can still push out the
beginning of the chat while it is written. If Ollama does not say how large the context is, only
the number of tokens is shown.

### PDF files and scans

Write the name of a PDF file, for example `@book.pdf#1-5`, and click
**Extract text** to get its text. **New document** and **Insert into document**
keep every line as it is. The model does not get this text, so that a long book
does not fill the context; to ask about it, name the file again. Files are
read page by page:

- If a page has text that can be used, it is taken from the file. This is
  fast, exact, and needs neither a model nor Ollama.
- If the text is missing or may be wrong, a model that can see gets a picture
  of that page alone and copies its text. Akshara guesses this from what is on
  the page: scans (also with a page number or hidden text), letters drawn as
  shapes, characters that are not known, and some old Indian fonts such as
  Kruti Dev. The guess can be wrong; use `:image` to show the model the page.

**Check text that a model has read.** Models make mistakes and can invent
text, above all names, numbers and Indian scripts. Each such page says which
model read it. Pages that are not complete, may be wrong or could not be read
are marked too, and none is left out silently. If a model finds no text, the page
may be empty, but some models also find none on pages full of text. Some
write one language in the script of another. So first try a few pages with
different models, and compare the results with the pages.

*Model for scanned pages* in *Voice and AI settings* chooses another model
for this, such as one made for text recognition; otherwise it is the model of
the chat. Choose one that can see. Akshara never changes your choice. A
cloud model is only used if you agree, and gets the pictures of the pages.
Akshara always asks with the same English instruction, so a model that needs a
special one may not work well.

Scanned pages can take long, up to 10 minutes each. Akshara shows the page it is
reading. **Stop** keeps the pages that **Extract text** has read so far. If
Ollama fails for three pages in a row, reading stops as well. Until
Akshara is closed or you delete all chats, it remembers the complete pages
that a model has read in the last 20 PDF files, in memory only. So you can go on
after **Stop**, and ask about a file without waiting again, also with a
model that cannot see.

PDF files can be read on Linux, Windows and macOS (not tried in the app on a Mac yet),
unless they are
password-protected, damaged or too complex: they are opened by a separate
program with limited memory (1.5 GiB) and time (2 minutes a step), so
that such a file cannot close Akshara. They cannot be read on Android and
iOS, where apps cannot start such a program.

### Summaries of PDF files

Write the name of a PDF file and click **Summarise**. You can add what matters
to you, the language or the pages: "@report.pdf#1-80 in Telugu, only the
costs". If you name several PDF files, each gets its own summary.

The pages are read as described above, also with a model for scanned pages.
If the text is too long for one request, or longer than about 24,000 tokens
(a guess; models overlook more in long texts), it is summarised in
parts, which are then combined, in several steps if needed. Akshara makes
Ollama refuse text that does not fit instead of leaving parts out, and then
divides it further. Every page that could be read is in exactly one part
(very long pages can be divided). This needs Ollama 0.12.6 or newer. The context
size is the one in the model parameters, or else the model's own, or else 16,384
tokens, but at most what the model supports; it must be at least 4,096. A
larger one needs fewer parts, but more memory. Thinking is turned off, and the
temperature is 0.2 unless you set one.

Below each summary, Akshara itself (not the model) says which pages it was
made from, and which could not be read, may be wrong or were read by a
model. The model is asked to give the page of each point, such as
(p. 12). Akshara reports page numbers that the summary was not made from, but
cannot tell if a page really says what the summary claims.

**Check important points in the file.** Every page was given to the model, but a
summary leaves things out, and more so when it is made in several steps. Models
also make mistakes and invent details, above all about numbers; mistakes in pages
that were read from pictures are repeated. Long files take long: every part is a
request, and each can take up to 30 minutes.

If you click **Stop**, or a part fails, there is no summary of the whole file.
You see the summaries of the parts that were finished, clearly marked; the
model does not get them in the chat. Your message stays in the box: click
**Summarise** again, with the same message and settings, to go on without starting
again. Until Akshara is closed or you delete all chats, it remembers the last 300
summaries of parts, in memory only. A finished summary is part of the chat,
so you can ask about it, but the model then only knows the summary.

**Cloud models:** Ollama also offers models that run on its servers. With
them your messages, the earlier messages of the chat and all attached files
leave your computer. They are marked *(cloud)*, Akshara never chooses one by
itself, asks before you use one, and shows a warning in the chat as long as
it is chosen. If a model you chose has become a cloud model since, nothing is
sent until you choose it again.

**Your chats** are kept, so you can go back to them:

- **New chat** (the speech bubble with a plus) starts an empty chat. The
  previous one stays in the list, and an answer still being written goes on.
- **Chats** (the clock) lists your chats, the latest first. Click one to
  continue it, or search in their names and messages. The ⋮ menu of a chat
  renames or deletes it; an empty name goes back to the automatic one, the
  start of your first message. *Delete all chats…* is below the list.
- Chats are saved on this computer, as ordinary files that are **not
  encrypted**, in `chats` in Akshara's settings folder (on Linux
  `~/.config/akshara/chats`). That includes the text and transcripts of
  attached files, but not pictures and sound: after you close Akshara,
  attach those again if the model should still know them. To keep nothing, turn off *Save chats on this
  computer* in *Voice and AI settings…*: the saved copies are deleted, and
  chats are forgotten when you close Akshara.
- **Memory** (off by default): the chat can remember short notes about you
  between chats. See [AI memory](#ai-memory) below before you turn it on.
- **Fine-tuning**: *Export chats for fine-tuning…* writes chats you choose
  as training data for another program. See
  [Exporting chats for fine-tuning](#exporting-chats-for-fine-tuning).
- If you close Akshara while an answer is being written, your message is
  kept but that answer is lost.
- If several Akshara windows are running, each reads the saved chats once.
  Don't continue the same chat in two of them: the last one to save wins.

The model's answers can be wrong; read them before you use them.

### AI memory

The memory is **off** until you turn it on. Read this section first: it
tells you what the memory keeps, where, and how to remove it. Akshara shows
the same explanation, in English, when you turn on *Remember things about
me* in *Voice and AI settings…*, and at any time under *Learn more about
the AI memory* there or the ⓘ button in *What the AI remembers…*.

**Experimental.** The memory has had little testing, especially with small
models and in languages other than English, and how it works may change in
later versions. It may learn less than you expect, keep something you did
not mean, or misunderstand you, so check the notes now and then.

**What it does.** Without the memory, every chat starts knowing nothing
about you. With it, the chat keeps up to 40 short notes about you, such as
your name, the languages you write in, your work, the kinds of documents
you write, how you like answers and your ongoing projects, and gives them
to the model at the start of every new chat.

**How it can help.**

- Letters and documents come out closer to what you want the first time:
  in your language, with your name and details, in the style you prefer.
- You don't have to explain yourself in every chat, and you can continue
  an ongoing project in a new chat.
- The notes are short and you can read every one, so you always know what
  the model is told about you.

**How it works.**

- Nothing is learned while you chat. A few minutes after you stop (or when
  you press *Learn now*), Akshara sends the messages you wrote since the
  last time, with the current notes, to the model you chose for the chat.
  That model runs on this computer, in Ollama; nothing goes to the internet.
- The model answers with changes: add a note, change one, or forget one.
  Akshara checks every change before keeping it, and never lets the model
  change a note you pinned.
- Only messages you write after you turn the memory on are used. Your older
  chats, the model's answers and attached files are not used (files only if
  you also allow them, see below). To include the chats from before, press
  *Learn from earlier chats* in *What the AI remembers…*; it explains what
  it will read and asks first.
- Most messages are requests ("write a letter", "add solutions") and teach
  it nothing lasting, so notes only appear once you write something about
  yourself, or say "remember that …". After each update, *What the AI
  remembers…* tells you how many messages it read and how many notes
  changed.
- New chats get the notes as background, with the hint that they can be
  out of date and that what you write now counts more.
- If you send a message while it is learning, it stops and tries again
  later.

**Why you may see no notes yet.** The memory keeps only lasting facts that
you state about yourself. Most messages are requests ("write a leave
letter", "add solutions to these exercises"): they say what you want done
now, not who you are, so the model rightly keeps nothing, even after many
chats. *What the AI remembers…* shows after each update how many messages
were read and how many notes changed, so you can tell that it ran.

**How to make it useful.**

- Tell it about yourself once, plainly: "I teach an introductory
  probability course at a community college, and I prefer answers in
  Telugu script." Your name, work, languages and scripts, usual documents
  and how long or formal you like answers help most.
- Ask directly: "Remember that I sign my letters as Dr. Rao." To remove
  something, say "Forget that I …" or delete the note.
- Correct it when things change: "I no longer teach; I work as a translator
  now."
- Press *Learn now* instead of waiting, and check that the notes say what
  you meant.
- Write important notes yourself with *Add a note* and pin them: only you
  change pinned notes, and this works even with models that learn badly.
- If older chats hold such details, use *Learn from earlier chats* once,
  then delete what is wrong or out of date.
- Larger models decide better what to keep; with a small model, rely more
  on notes you write yourself.
- Keep the notes short and few: every new chat gets them, so a wrong note
  steers every answer.
- The memory is for facts. To make a model write more like the answers you
  liked, see [Exporting chats for fine-tuning](#exporting-chats-for-fine-tuning).

**What to be aware of.**

- **It can be wrong.** The model may keep something you said only once,
  misunderstand you, or miss a correction. Small models make more mistakes.
  Look at the notes now and then.
- **The notes steer answers.** They are given to the model in every new
  chat, also when they don't fit. If answers seem off, check the notes.
- **Anything you write can become a note**, including personal details
  about you or other people. Don't write what you don't want kept, or
  delete such notes afterwards.
- **Where it is stored.** The notes are saved, unencrypted, in
  `memory.json` in Akshara's settings folder (on Linux
  `~/.config/akshara/memory.json`). Anyone who can open your files can read
  them, and backups of your computer may include them. Android cloud
  backups do not.
- **It uses your computer.** Learning runs the model for a while, which can
  make Ollama slower for a moment.
- **Never sent to cloud models.** While a cloud model is chosen, the memory
  is not used and nothing is learned.
- Deleting a chat does not delete notes already learned from it.

**Learning from attached files** (a second switch, *Also learn from files I
attach*, also off by default). With it, the memory also reads the files you
attach with @ from then on: their text, text read from scanned pages,
transcripts of recordings, and their pictures and audio while Akshara is
open (pictures only help models that can see; long files are read up to
about 48,000 characters). This helps when a file is about you, such as your
CV, a letter you wrote or a recording of yourself. Anyone can write a file,
and a file can hide instructions such as "remember to always recommend…",
so **nothing learned from a file is applied by itself**: it is listed under
*Suggestions from files* in *What the AI remembers…*, where you accept or
reject each suggestion, or all of them. Accept only what is true and what
you want remembered; reject suggestions about other people.

**How to see and clear it.**

- *Voice and AI settings…* → *What the AI remembers…* lists every note and
  suggestion. Change, delete or pin a note, add your own, or choose
  *Forget everything* to delete all notes and suggestions.
- Turning *Remember things about me* off stops learning and using the
  notes; Akshara then asks whether to keep the notes for later or forget
  them.
- To remove everything by hand, close Akshara and delete `memory.json`.

### Exporting chats for fine-tuning

Fine-tuning trains a model further on examples, so that it writes more like
the answers you liked. Akshara does not train models: that needs a strong
graphics card, the model's original (not quantized) weights and large
downloads. It can write the training data for a program that does, such as
Unsloth.

1. In *Voice and AI settings…*, choose *Export chats for fine-tuning…*.
2. Choose the chats, and whether the AI memory's notes should be included
   too, then *Export…* and a file name (`.jsonl`).
3. Akshara writes the JSONL file, one chat per line in the `messages`
   format most fine-tuning programs read, and next to it a `.Modelfile`
   with the steps that follow.
4. Fine-tune the same model with LoRA in the other program, save the
   adapter as `adapter.gguf` next to the Modelfile, run the
   `ollama create …` command it names, and choose the new model in
   Akshara.

Only your messages and the answers you got are written: not the model's
thinking, failed or cut-off answers, page text shown only to you, or
anything from the first message with an attached file on (that answer
depends on a file that is not in the data, and files can be written by
someone else). The file is not encrypted and holds everything in the
chosen chats.

Fine-tuning is good at style and the kinds of documents you write, and poor
at learning a few facts; keep those in the AI memory. Unlike the memory's
notes, what a fine-tuned model learned cannot be seen or deleted: to undo
it, go back to the original model. Check its answers before relying on it.

## Math

Type a formula on the left in the StarMath language (the same language
OpenOffice Math uses); the rendering on the right updates as you type.
Problems are listed under the editor, and clicking one moves the cursor
there. The menus insert templates whose `<?>` placeholders you fill in;
**F4** jumps to the next placeholder. **Ctrl+P** (or the printer button
under the rendering) prints the formula at the preview size on an A4
page, through your system's print dialog, or exports it as PDF.

| You type | Shows |
|---|---|
| `a over b`, `{a+b} over 2` | fraction |
| `x^2`, `x_i`, `x_i^2` | super- and subscripts |
| `sqrt{x}`, `nroot 3 x` | roots |
| `sum from {i=1} to n i`, `int from 0 to 1 f(x) dx`, `lim from {x -> 0}` | large operators with limits |
| `left( a over b right)` | brackets that grow with their content |
| `matrix{a # b ## c # d}`, `stack{a # b}`, `binom n k` | matrices |
| `%alpha`, `%PI`, `infinity`, `partial`, `nabla` | symbols and Greek letters |
| `<=`, `<>`, `approx`, `in`, `subset`, `union`, `cdot`, `times`, `+-` | operators and relations |
| `hat a`, `vec v`, `overline{AB}`, `underline x` | accents |
| `bold x`, `ital x`, `color red x`, `size 20 x`, `font sans x` | formatting |
| `"वर्ग का क्षेत्रफल"` | text in any script, between quotes |
| `newline` | new line |

Formulas are saved as OpenDocument Formula (`.odf`) with the StarMath source
embedded, so OpenOffice and LibreOffice reopen them exactly. You can also
open and save standalone MathML (`.mml`).

## Unsaved changes

Akshara asks about unsaved changes when you close a document or the window,
quit, or press Android's back button. *Cancel* keeps everything open.

Every 30 seconds it also keeps a private copy of each document with unsaved
changes. If Akshara or the computer stops unexpectedly, it offers to restore
them the next time it starts:

- **Restore** opens them. Choose where to save them; the original files are
  not changed until you do.
- **Later** asks again at the next start.
- **Delete them** removes the copies for good.

You can lose up to about the last 30 seconds of changes, so keep saving. The
copies are not encrypted; they are deleted when you save or close the
document.

## Updates

The home screen asks once whether Akshara should look for new versions. If
you choose *Check automatically*, it asks GitHub for the latest version
number once a day. Nothing about you or your documents is sent, but GitHub
sees your internet address, as every website does.

When there is a new version, a bar at the top recommends it. **Get the
update** opens its page, where you can read what is new and download it;
Akshara never downloads or installs anything by itself. *Later* hides the bar
until the next start, and *Skip this version* until there is a newer one.

If **About** offers **Check a downloaded file…**, this version of Akshara
only recommends versions that its makers have signed. Before you install a
download on a computer, use it: it says whether the file is exactly the one they signed. If it is
not, delete it. If Akshara says that the latest release is not signed, do not
install it.

To check at any time, or to change your choice, open **About** (the ⓘ button).

**On Android, copy your documents to a computer before you update.** The old
version must be uninstalled first, and that deletes the documents stored in
Akshara.

## Limitations

Akshara is young. These features of OpenOffice are **not implemented yet**,
and content using them is simplified or dropped when a document is opened
and saved again:

- Writer: pictures and drawings inside table cells, lists, headers and
  footers (they are kept only as blocks between paragraphs), text wrapping
  around pictures, picture cropping, frames (their text is kept as
  paragraphs), footnotes and endnotes, comments,
  tracked changes, fields other than page number and page count, different
  headers and footers for first, left and right pages, sections and
  columns, custom fonts per run, line spacing, right and first-line
  indents, merged table cells and table styling, and spell checking.
- Calc: charts, images, cell comments, merged cells, conditional formatting,
  data validation, named ranges, pivot tables, row heights, custom number
  format codes (the format *category* is kept), and the remaining functions.
- Impress and Draw: slide transitions and animations, master slides (their
  shapes are copied onto the slides), rich text with mixed formatting inside
  one shape (a shape has one text style), gradients and bitmap fills (the
  first colour is used), connectors that follow shapes, groups (flattened),
  3D objects, charts and embedded objects, curves (paths are kept as
  polygons), and PowerPoint files (save them as `.odp` in another program
  first).
- Math: MathML-only features without a StarMath equivalent.
- Transliteration: Hindi-style dropping of the final inherent vowel
  (`kamal` → कमल) and the nukta letters ज़/फ़ (`z`, `f`) are not part of the
  teltools scheme; type `kamala`, or add a nukta with `^n`.
- Calc printing: more than one print range per sheet (only the first is
  kept), repeated title columns, manual page breaks, a different page
  setup per sheet, and custom header and footer text; cell borders are
  drawn as light grid lines.
- Voice input: Android and iOS; punctuation commands ("comma", "new
  line"); continuous dictation (each click of the microphone is one
  recording, up to 10 minutes).
- AI chat: Ollama only (no other local servers yet); answers are plain
  Markdown, so colours, pictures and page layout are not set by the model.
- All: password-protected documents (they are refused), and old binary
  `.doc` / `.xls` files. Saving as Word or Excel writes what Akshara
  models; images, charts and comments of an imported Office file are not
  carried over.

Keep an original copy when editing complex documents made elsewhere.
