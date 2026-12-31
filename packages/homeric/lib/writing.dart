/// Optional writing features for Homeric editors.
///
/// Editing behaviour a host switches on per app, built only on the public
/// seams of `package:homeric/homeric.dart`. The core library does not
/// export these types and no core module imports them.
///
/// - Typing rules, installed on a controller by a [HomericWritingKit]:
///   [HomericSmartPunctuation], [HomericWrapShortcuts] (⌘B ⌘I ⌘E ⌘⇧S),
///   [HomericTypedWraps] (a typed `{`, `[`, `=`… wraps the selection; an
///   `@` can make it a mention, for a host's `@` menu),
///   [HomericFootnotePunctuation], keyboard-only list nesting
///   [HomericListNesting], indenting paragraphs and list lines alike
///   [HomericBlockIndent] (Tab, Shift-Tab) and the soft word cap
///   [HomericBrevity].
/// - Typed syntax, folded away in live preview by [HomericSyntax]:
///   markdown, `[[links]]` ([HomericWikiLinks], [HomericLinkQuery]),
///   `@` mentions being typed ([HomericMentionQuery]),
///   `#tags` ([HomericTags]), to-dos ([HomericChecklists]), `---`
///   dividers ([HomericDivider]), and the writing layer of asides,
///   comments, annotations, footnotes, strikes, drop caps and images
///   ([HomericMarkScan]), and sentence alternatives, other versions of a
///   sentence kept beside it as `~[words]` ([HomericAlternativeSet]).
/// - Presentation: [HomericTypography], [HomericListGlyphs], hanging list
///   lines ([HomericListHang], [HomericListLine]),
///   [HomericWritingWidth] and focus dimming ([HomericFocusDimController]).
library;

export 'src/writing/block_family.dart';
export 'src/writing/block_indent.dart';
export 'src/writing/brevity.dart';
export 'src/writing/clarity.dart';
export 'src/writing/checklists.dart';
export 'src/writing/divider.dart';
export 'src/writing/focus_dim.dart';
export 'src/writing/footnote_punctuation.dart';
export 'src/writing/hyphenation.dart';
export 'src/writing/format_bar.dart';
export 'src/writing/inline_annotation_shortcut.dart';
export 'src/writing/link_words.dart';
export 'src/writing/list_glyphs.dart';
export 'src/writing/list_hang.dart';
export 'src/writing/mark_deletes.dart';
export 'src/writing/list_nesting.dart';
export 'src/writing/list_numbering.dart';
export 'src/writing/marker_stroke.dart';
export 'src/writing/mentions.dart';
export 'src/writing/note_marks.dart';
export 'src/writing/open_pairs.dart';
export 'src/writing/phrase_rules.dart';
export 'src/writing/quote_continuation.dart';
export 'src/writing/sentence_alternatives.dart';
export 'src/writing/sentences.dart';
export 'src/writing/smart_punctuation.dart';
export 'src/writing/system_corrections.dart';
export 'src/writing/syntax_decorations.dart';
export 'src/writing/tags.dart';
export 'src/writing/typed_pairs.dart';
export 'src/writing/typed_wraps.dart';
export 'src/writing/typography.dart';
export 'src/writing/wiki_links.dart';
export 'src/writing/wrap_shortcuts.dart';
export 'src/writing/writing_feature.dart';
export 'src/writing/writing_kit.dart';
export 'src/writing/writing_width.dart';
