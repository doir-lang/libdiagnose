/// Ariadne-style rendering for `diagnose.diagnostics.Manager`: ANSI or plain-text output, Unicode or ASCII box drawing, tab-stop expansion, span underlines, and cross-file annotation blocks.
module diagnose.render;

static import diagnose.diagnostics;
static import diagnose.source_location;
static import fp.algorithms;
static import fp.dynarray;
static import fp.io;
static import fp.string;
static import fp.string.numbers;
static import fp.string.utf;
static import std.algorithm.comparison;
static import std.algorithm.sorting;
static import std.typecons;

@nogc nothrow:


// --- public types ------------------------------------------------------------

/// Whether rendered output includes ANSI escape sequences for color and emphasis.
///
/// Examples:
/// ---
/// assert(ColorMode.ansi != ColorMode.plain);
/// ---
enum ColorMode {
	ansi, /// Emit ANSI color and bold escape sequences.
	plain, /// Omit all ANSI escape sequences, suitable for `NO_COLOR`, logs, and plain-text diffs.
}

/// Which characters `render` uses for borders, underlines, and connectors.
///
/// Examples:
/// ---
/// assert(CharSet.unicode != CharSet.ascii);
/// ---
enum CharSet {
	unicode, /// UTF-8 box-drawing characters (`┌─`, `│`, `·`, `➤`, `─`, `┬`, `└─`).
	ascii, /// 7-bit ASCII characters (`+-`, `|`, `:`, `>`, `^`, `` `- ``).
}

/// The widest tab stop `RenderConfig.tabWidth` may set.
enum size_t maxTabWidth = 64;

/// Formatting options for `render` and `printAll`.
///
/// Examples:
/// ---
/// immutable config = RenderConfig(4, ColorMode.plain, CharSet.ascii);
/// assert(config.tabWidth == 4);
/// assert(config.color == ColorMode.plain);
/// ---
struct RenderConfig {
	size_t tabWidth = 4; /// Number of terminal columns per tab stop; at least 1 and at most `maxTabWidth`.
	ColorMode color = ColorMode.ansi; /// Whether to emit ANSI color and style escape codes.
	CharSet charSet = CharSet.unicode; /// Whether to draw borders and connectors with Unicode or ASCII.
}


// --- rendering and printing --------------------------------------------------

/// Renders every diagnostic in `manager` into a new `fp.string.String`: headers, highlighted source lines with span underlines and annotations, foreign-file blocks, and a summary count.
/// An empty manager returns a valid empty string, while a refused allocation returns a null `Nullable`.
/// The caller frees a non-null result with `fp.string.free`.
///
/// Params:
///   manager = Manager holding diagnostics and registered sources.
///   config = Formatting options controlling colors, character set, and tab width.
///
/// Returns: Rendered `fp.string.String`, or null if an allocation was refused.
///
/// Examples:
/// ---
/// static import diagnose.diagnostics;
/// static import diagnose.source_location;
/// static import fp.string;
/// diagnose.diagnostics.Manager manager;
/// scope(exit) diagnose.diagnostics.free(manager);
/// assert(diagnose.diagnostics.addSource(manager, "a.c", "int x = y;\n"));
/// diagnose.diagnostics.Diagnostic diagnostic;
/// diagnostic.kind = diagnose.diagnostics.Kind.error;
/// diagnostic.message = fp.string.clone("undefined identifier").get;
/// diagnostic.location = diagnose.source_location.Location(diagnose.source_location.LineColumnRange("a.c", diagnose.source_location.LineColumn(1, 9), diagnose.source_location.LineColumn(1, 10)));
/// assert(diagnose.diagnostics.push(manager, diagnostic) !is null);
/// auto rendered = render(manager);
/// assert(!rendered.isNull);
/// scope(exit) fp.string.free(rendered.get);
/// assert(fp.string.contains(rendered.get, "undefined identifier", 0));
/// ---
std.typecons.Nullable!(fp.string.String) render(ref const diagnose.diagnostics.Manager manager, RenderConfig config = RenderConfig.init) @trusted {
	assert(diagnose.diagnostics.validateInvariants(manager), "manager invariants violated before render");
	assert(config.tabWidth >= 1, "tabWidth must be at least 1");
	assert(config.tabWidth <= maxTabWidth, "tabWidth must be at most maxTabWidth");

	Output output;
	output.config = config;
	foreach (i; 0 .. fp.dynarray.size(manager.diagnostics))
		appendDiagnostic(output, manager.diagnostics[i], manager.sourceFiles);
	appendSummary(output, manager);
	if (output.failed) {
		fp.string.free(output.text);
		return typeof(return).init;
	}

	assert(fp.dynarray.size(manager.diagnostics) == 0 || fp.string.size(output.text) > 0, "non-empty manager rendered non-empty text");
	return typeof(return)(output.text);
}

/// Renders every diagnostic in `manager` and writes the UTF-8 result to `descriptor` (standard error by default) through `fp.io.writeAll`.
///
/// Params:
///   manager = Manager holding diagnostics and registered sources.
///   descriptor = Open file descriptor to write to.
///   config = Formatting options controlling colors, character set, and tab width.
///
/// Returns: True if all bytes were written (or if there were no diagnostics), or false on allocation refusal or write failure.
///
/// Examples:
/// ---
/// static import diagnose.diagnostics;
/// diagnose.diagnostics.Manager manager;
/// scope(exit) diagnose.diagnostics.free(manager);
/// assert(printAll(manager));
/// ---
bool printAll(ref const diagnose.diagnostics.Manager manager, fp.io.Descriptor descriptor = fp.io.Console.error, RenderConfig config = RenderConfig.init) {
	assert(diagnose.diagnostics.validateInvariants(manager), "manager invariants violated before printAll");
	assert(config.tabWidth >= 1, "tabWidth must be at least 1");
	assert(config.tabWidth <= maxTabWidth, "tabWidth must be at most maxTabWidth");

	auto rendered = render(manager, config);
	if (rendered.isNull) return false;
	scope(exit) fp.string.free(rendered.get);
	if (fp.string.size(rendered.get) == 0) return true;
	return fp.io.writeAll(descriptor, fp.string.slice(rendered.get));
}


// --- helpers -----------------------------------------------------------------

private struct Output {
	RenderConfig config;
	fp.string.String text;
	bool failed;
}

private struct Glyphs {
	const(char)[] topLeft;
	const(char)[] vertical;
	const(char)[] dot;
	const(char)[] arrow;
	const(char)[] bottomLeft;
	const(char)[] underline;
	const(char)[] anchor;
}

private immutable Glyphs unicodeGlyphs = Glyphs("┌─", "│", "·", "➤", "└─", "─", "┬");
private immutable Glyphs asciiGlyphs = Glyphs("+-", "|", ":", ">", "`-", "^", "^");

private immutable(Glyphs) glyphsOf(CharSet charSet) {
	return charSet == CharSet.unicode ? unicodeGlyphs : asciiGlyphs;
}

private void put(Args...)(ref Output output, Args pieces) {
	if (!output.failed) output.failed = !fp.string.append(output.text, pieces);
}

private void putStyle(ref Output output, const(char)[] escape) {
	if (output.config.color == ColorMode.ansi) put(output, escape);
}

private void pushOrFail(A, T)(ref Output output, ref A array, T value) {
	if (!fp.dynarray.pushBack(array, value)) output.failed = true;
}

private struct KindStyle {
	const(char)[] color;
	const(char)[] name;
}

private immutable KindStyle[diagnose.diagnostics.Kind.max + 1] kindStyles = [
	KindStyle(diagnose.diagnostics.Ansi.cyan, "Info"),
	KindStyle(diagnose.diagnostics.Ansi.blue, "Note"),
	KindStyle(diagnose.diagnostics.Ansi.yellow, "Warning"),
	KindStyle(diagnose.diagnostics.Ansi.red, "Error"),
];

private size_t digitCount(size_t value) {
	size_t count = 1;
	while (value >= 10) {
		value /= 10;
		++count;
	}

	assert(count < fp.string.numbers.maxDecimalSize, "digit count fits decimal buffer");
	return count;
}

private void appendSpaces(ref Output output, size_t count) {
	static immutable string spaces = "                                ";
	while (count > 0) {
		immutable chunk = count < spaces.length ? count : spaces.length;
		put(output, spaces[0 .. chunk]);
		count -= chunk;
	}
}

private void appendPadded(ref Output output, size_t value, size_t width) {
	assert(width < fp.string.numbers.maxDecimalSize, "padding width fits decimal buffer");
	assert(digitCount(value) <= width, "number fits inside the padding width");

	immutable before = fp.string.size(output.text);
	appendSpaces(output, width - digitCount(value));
	put(output, value);

	assert(output.failed || fp.string.size(output.text) - before == width, "padded number fills the width exactly");
}

private void appendGutter(ref Output output, size_t width, const(char)[] marker) {
	put(output, " ");
	putStyle(output, diagnose.diagnostics.Ansi.cyan);
	putStyle(output, diagnose.diagnostics.Ansi.bold);
	appendSpaces(output, width);
	put(output, marker);
	putStyle(output, diagnose.diagnostics.Ansi.reset);
}

// The notice drawn in place of a file's lines when it is not registered.
private void appendMissingSource(ref Output output) {
	put(output, " ");
	putStyle(output, diagnose.diagnostics.Ansi.yellow);
	putStyle(output, diagnose.diagnostics.Ansi.bold);
	put(output, "(source not available)");
	putStyle(output, diagnose.diagnostics.Ansi.reset);
	put(output, "\n");
}

private void appendContinuationRow(ref Output output, size_t width) {
	immutable glyphs = glyphsOf(output.config.charSet);
	appendGutter(output, width, " ");
	putStyle(output, diagnose.diagnostics.Ansi.cyan);
	putStyle(output, diagnose.diagnostics.Ansi.bold);
	put(output, glyphs.dot);
	putStyle(output, diagnose.diagnostics.Ansi.reset);
	put(output, "\n");
}


// Zero-width codepoints as [low, high] pairs: combining marks, joiners, and variation selectors common in source text.
private immutable uint[2][] zeroWidthRanges = [
	[0x0300, 0x036F], // Combining Diacritical Marks
	[0x0483, 0x0489], // Cyrillic combining marks
	[0x0591, 0x05BD], [0x05BF, 0x05BF], [0x05C1, 0x05C2], [0x05C4, 0x05C5], [0x05C7, 0x05C7], // Hebrew points
	[0x0610, 0x061A], [0x064B, 0x065F], [0x0670, 0x0670], [0x06D6, 0x06DC], [0x06DF, 0x06E4], [0x06E7, 0x06E8],
	[0x06EA, 0x06ED], // Arabic marks
	[0x1AB0, 0x1AFF], // Combining Diacritical Marks Extended
	[0x1DC0, 0x1DFF], // Combining Diacritical Marks Supplement
	[0x200B, 0x200F], // Zero-width space, joiners, and marks
	[0x202A, 0x202E], // Directional formatting
	[0x2060, 0x2064], // Word joiner and invisible operators
	[0x20D0, 0x20FF], // Combining Diacritical Marks for Symbols
	[0xFE00, 0xFE0F], // Variation selectors
	[0xFE20, 0xFE2F], // Combining half marks
	[0xFEFF, 0xFEFF], // Zero-width no-break space (BOM)
	[0xE0100, 0xE01EF], // Variation selectors supplement
];

// Double-width codepoints as [low, high] pairs, approximating East Asian Width Wide/Fullwidth and emoji.
private immutable uint[2][] wideRanges = [
	[0x1100, 0x115F], // Hangul Jamo
	[0x2329, 0x232A], // Angle brackets
	[0x2E80, 0x303E], // CJK Radicals, Kangxi, CJK Symbols and Punctuation
	[0x3041, 0x33FF], // Hiragana to CJK Compatibility
	[0x3400, 0x4DBF], // CJK Extension A
	[0x4E00, 0x9FFF], // CJK Unified Ideographs
	[0xA000, 0xA4CF], // Yi Syllables and Radicals
	[0xAC00, 0xD7A3], // Hangul Syllables
	[0xF900, 0xFAFF], // CJK Compatibility Ideographs
	[0xFE30, 0xFE4F], // CJK Compatibility Forms
	[0xFF00, 0xFF60], [0xFFE0, 0xFFE6], // Fullwidth Forms
	[0x16FE0, 0x16FE4], [0x17000, 0x18CFF], [0x1B000, 0x1B2FF], // CJK Extensions and scripts
	[0x1F004, 0x1F004], [0x1F0CF, 0x1F0CF], // Mahjong and playing-card symbols
	[0x1F300, 0x1FAFF], // Misc symbols, emoji, and pictographs
	[0x20000, 0x3FFFD], // CJK Extension B onwards
];

private size_t codepointDisplayWidth(uint codepoint) {
	assert(codepoint <= 0x10FFFF, "codepoint is within Unicode range");

	if (codepoint >= 0x20 && codepoint < 0x7F) return 1;
	if (codepoint == 0 || fp.string.utf.inRanges(zeroWidthRanges, codepoint)) return 0;
	if (fp.string.utf.inRanges(wideRanges, codepoint)) return 2;
	return 1;
}

private size_t tabAdvance(size_t displayColumn, size_t tabWidth) {
	assert(displayColumn >= 1, "display columns count from 1");
	assert(tabWidth >= 1, "tabWidth is at least 1");

	return tabWidth - ((displayColumn - 1) % tabWidth);
}

private size_t byteColumnToDisplayColumn(const(char)[] line, size_t byteColumn, size_t tabWidth) {
	assert(byteColumn >= 1, "byte columns count from 1");
	assert(tabWidth >= 1, "tabWidth is at least 1");

	immutable target = byteColumn - 1;
	size_t i = 0;
	size_t column = 1;
	while (i < target && i < line.length) {
		if (line[i] == '\t') {
			column += tabAdvance(column, tabWidth);
			++i;
			continue;
		}
		immutable decoded = fp.string.utf.decode(line, i);
		if (!decoded.valid) {
			++column;
			continue;
		}
		column += codepointDisplayWidth(decoded.codepoint);
	}
	return column;
}

private void appendExpandedSegment(ref Output output, const(char)[] segment, ref size_t displayColumn) {
	size_t chunkStart = 0;
	size_t i = 0;
	while (i < segment.length) {
		if (segment[i] == '\t') {
			if (i > chunkStart) put(output, segment[chunkStart .. i]);
			immutable spaces = tabAdvance(displayColumn, output.config.tabWidth);
			appendSpaces(output, spaces);
			displayColumn += spaces;
			++i;
			chunkStart = i;
			continue;
		}
		immutable decoded = fp.string.utf.decode(segment, i);
		if (!decoded.valid) {
			++displayColumn;
			continue;
		}
		displayColumn += codepointDisplayWidth(decoded.codepoint);
	}
	if (chunkStart < segment.length) put(output, segment[chunkStart .. $]);
}


private struct AnnotatedSpan {
	const(diagnose.diagnostics.Diagnostic.Annotation)* annotation;
	size_t startColumn;
	size_t endColumn;
}

private bool byStartColumnDescending(in AnnotatedSpan left, in AnnotatedSpan right) {
	return left.startColumn > right.startColumn;
}

private size_t effectiveColumn(size_t column, size_t lineLength) {
	return column == 0 ? lineLength + 1 : column;
}

// The byte column `column` names in a line of `lineLength` bytes, at most one past its end.
private size_t clampedColumn(size_t column, size_t lineLength) {
	return std.algorithm.comparison.min(effectiveColumn(column, lineLength), lineLength + 1);
}

private AnnotatedSpan resolveSpan(const(diagnose.diagnostics.Diagnostic.Annotation)* annotation, diagnose.source_location.LineColumnRange range, size_t lineNumber, const(char)[] line, size_t tabWidth) {
	immutable startByte = effectiveColumn(range.start.column, line.length);
	immutable startColumn = byteColumnToDisplayColumn(line, startByte, tabWidth);
	immutable endLine = range.end.line == 0 ? range.start.line : range.end.line;
	size_t endByte = startByte;
	if (endLine > lineNumber) endByte = line.length + 1;
	else if (endLine == lineNumber) endByte = effectiveColumn(range.end.column, line.length);
	immutable rawEndColumn = byteColumnToDisplayColumn(line, endByte, tabWidth);
	immutable endColumn = rawEndColumn > startColumn ? rawEndColumn : startColumn + 1;
	return AnnotatedSpan(annotation, startColumn, endColumn);
}

private fp.dynarray.DynamicArray!AnnotatedSpan collectMainLineAnnotations(ref Output output, ref const diagnose.diagnostics.Diagnostic diagnostic, ref const diagnose.diagnostics.SourceFile file, size_t lineNumber, const(char)[] line) @trusted {
	fp.dynarray.DynamicArray!AnnotatedSpan result;
	const mainFile = diagnose.source_location.fileOf(diagnostic.location);
	foreach (i; 0 .. fp.dynarray.size(diagnostic.annotations)) {
		const annotation = &diagnostic.annotations[i];
		const annotationFile = diagnose.source_location.fileOf(annotation.range);
		if (annotationFile.length != 0 && annotationFile != mainFile) continue;
		const resolved = diagnose.diagnostics.resolveInFile(file, annotation.range);
		if (resolved.start.line == lineNumber)
			pushOrFail(output, result, resolveSpan(annotation, resolved, lineNumber, line, output.config.tabWidth));
	}
	std.algorithm.sorting.sort!byStartColumnDescending(fp.dynarray.slice(result));
	return result;
}

private struct ForeignGroup {
	const(char)[] file;
	fp.dynarray.DynamicArray!(const(diagnose.diagnostics.Diagnostic.Annotation)*) annotations;
}

private fp.dynarray.DynamicArray!AnnotatedSpan collectForeignLineAnnotations(ref Output output, ref const fp.dynarray.DynamicArray!(const(diagnose.diagnostics.Diagnostic.Annotation)*) group, ref const diagnose.diagnostics.SourceFile foreign, size_t lineNumber, const(char)[] line) @trusted {
	fp.dynarray.DynamicArray!AnnotatedSpan result;
	foreach (i; 0 .. fp.dynarray.size(group)) {
		const resolved = diagnose.diagnostics.resolveInFile(foreign, group[i].range);
		if (resolved.start.line == lineNumber)
			pushOrFail(output, result, resolveSpan(group[i], resolved, lineNumber, line, output.config.tabWidth));
	}
	std.algorithm.sorting.sort!byStartColumnDescending(fp.dynarray.slice(result));
	return result;
}

private bool byFileAscending(in ForeignGroup left, in ForeignGroup right) {
	return left.file < right.file;
}

private fp.dynarray.DynamicArray!ForeignGroup collectForeignGroups(ref Output output, ref const diagnose.diagnostics.Diagnostic diagnostic) @trusted {
	fp.dynarray.DynamicArray!ForeignGroup groups;
	const mainFile = diagnose.source_location.fileOf(diagnostic.location);
	foreach (i; 0 .. fp.dynarray.size(diagnostic.annotations)) {
		const annotation = &diagnostic.annotations[i];
		const annotationFile = diagnose.source_location.fileOf(annotation.range);
		if (annotationFile.length == 0 || annotationFile == mainFile) continue;

		size_t found = 0;
		while (found < fp.dynarray.size(groups) && groups[found].file != annotationFile) ++found;
		if (found < fp.dynarray.size(groups)) {
			pushOrFail(output, groups[found].annotations, annotation);
			continue;
		}
		ForeignGroup group = ForeignGroup(annotationFile);
		pushOrFail(output, group.annotations, annotation);
		pushOrFail(output, groups, group);
	}
	std.algorithm.sorting.sort!byFileAscending(fp.dynarray.slice(groups));

	foreach (index; 1 .. fp.dynarray.size(groups))
		assert(groups[index - 1].file < groups[index].file, "foreign groups are strictly sorted and unique");
	foreach (index; 0 .. fp.dynarray.size(groups)) {
		assert(groups[index].file.length > 0, "foreign group has non-empty filename");
		assert(groups[index].file != mainFile, "foreign group is distinct from diagnostic file");
	}
	return groups;
}

private void appendUnderlineRow(ref Output output, ref const fp.dynarray.DynamicArray!AnnotatedSpan sorted, size_t width, size_t primaryStartColumn, size_t primaryEndColumn, const(char)[] kindColor) @trusted {
	immutable spanCount = fp.dynarray.size(sorted);
	immutable showPrimary = output.config.color == ColorMode.plain && primaryEndColumn > primaryStartColumn;
	bool hasSpan = showPrimary;
	size_t lastColumn = showPrimary ? primaryEndColumn - 1 : 0;
	foreach (i; 0 .. spanCount) {
		if (sorted[i].endColumn > sorted[i].startColumn + 1) hasSpan = true;
		if (sorted[i].endColumn - 1 > lastColumn) lastColumn = sorted[i].endColumn - 1;
	}
	if (!hasSpan || lastColumn == 0) return;

	immutable glyphs = glyphsOf(output.config.charSet);
	put(output, " ");
	appendGutter(output, width, glyphs.vertical);
	put(output, "   ");
	const(char)[] activeColor = null;
	foreach (column; 1 .. lastColumn + 1) {
		const(char)[] cellColor = null;
		const(char)[] cellGlyph = " ";
		size_t bestWidth = size_t.max;
		bool isAnchor = false;
		foreach (i; 0 .. spanCount) {
			const span = sorted[i];
			if (column < span.startColumn || column >= span.endColumn) continue;
			immutable spanWidth = span.endColumn - span.startColumn;
			if (column == span.startColumn && !isAnchor) {
				isAnchor = true;
				cellColor = span.annotation.color;
				cellGlyph = glyphs.anchor;
				bestWidth = spanWidth;
			} else if (!isAnchor && spanWidth < bestWidth) {
				cellColor = span.annotation.color;
				cellGlyph = glyphs.underline;
				bestWidth = spanWidth;
			}
		}
		if (cellColor is null && showPrimary && column >= primaryStartColumn && column < primaryEndColumn) {
			cellColor = kindColor;
			cellGlyph = glyphs.underline;
		}
		if (cellColor != activeColor) {
			if (activeColor !is null) putStyle(output, diagnose.diagnostics.Ansi.reset);
			if (cellColor !is null) putStyle(output, cellColor);
			activeColor = cellColor;
		}
		put(output, cellGlyph);
	}
	if (activeColor !is null) putStyle(output, diagnose.diagnostics.Ansi.reset);
	put(output, "\n");
}

private void appendAnnotations(ref Output output, ref const fp.dynarray.DynamicArray!AnnotatedSpan sorted, size_t width) @trusted {
	immutable spanCount = fp.dynarray.size(sorted);
	foreach (i; 1 .. spanCount)
		assert(sorted[i - 1].startColumn >= sorted[i].startColumn, "annotations are ordered rightmost first");

	immutable glyphs = glyphsOf(output.config.charSet);
	foreach (i; 0 .. spanCount) {
		put(output, " ");
		appendGutter(output, width, glyphs.vertical);
		put(output, "   ");

		// Walk remaining annotations left-to-right to draw vertical bars for connectors still to come.
		size_t column = 1;
		size_t later = spanCount;
		while (later > i + 1) {
			--later;
			immutable nextColumn = sorted[later].startColumn;
			if (nextColumn >= sorted[i].startColumn) break;
			if (nextColumn < column) continue;
			while (later > i + 1 && sorted[later - 1].startColumn == nextColumn) --later;
			appendSpaces(output, nextColumn - column);
			putStyle(output, sorted[later].annotation.color);
			put(output, glyphs.vertical);
			putStyle(output, diagnose.diagnostics.Ansi.reset);
			column = nextColumn + 1;
		}
		if (column < sorted[i].startColumn) appendSpaces(output, sorted[i].startColumn - column);

		const annotation = sorted[i].annotation;
		putStyle(output, annotation.color);
		put(output, glyphs.bottomLeft, " ");
		putStyle(output, diagnose.diagnostics.Ansi.reset);
		put(output, fp.string.slice(annotation.message), "\n");
	}
}

private void appendSourceLine(ref Output output, size_t lineNumber, size_t width, const(char)[] kindColor) {
	assert(lineNumber >= 1, "line numbers count from 1");
	assert(digitCount(lineNumber) <= width, "line number fits inside gutter width");

	immutable glyphs = glyphsOf(output.config.charSet);
	put(output, " ");
	putStyle(output, diagnose.diagnostics.Ansi.cyan);
	putStyle(output, diagnose.diagnostics.Ansi.bold);
	appendPadded(output, lineNumber, width);
	put(output, " ", glyphs.vertical, " ");
	putStyle(output, diagnose.diagnostics.Ansi.reset);
	putStyle(output, kindColor);
	put(output, glyphs.arrow, " ");
	putStyle(output, diagnose.diagnostics.Ansi.reset);
}

private void appendMainLine(ref Output output, ref const diagnose.diagnostics.Diagnostic diagnostic, diagnose.source_location.LineColumnRange location, ref const diagnose.diagnostics.SourceFile file, size_t lineNumber, size_t width, const(char)[] kindColor) @trusted {
	assert(width >= 1, "gutter width is at least 1");

	if (!diagnose.diagnostics.hasLine(file, lineNumber)) return;
	immutable startLine = location.start.line;
	immutable endLine = location.end.line;
	const line = diagnose.diagnostics.lineText(file, lineNumber);
	appendSourceLine(output, lineNumber, width, kindColor);

	size_t startColumn = line.length + 1;
	size_t endColumn = line.length + 1;
	if (lineNumber >= startLine && lineNumber <= endLine) {
		startColumn = 1;
		if (lineNumber == startLine) startColumn = clampedColumn(location.start.column, line.length);
		if (lineNumber == endLine) endColumn = std.algorithm.comparison.max(startColumn, clampedColumn(location.end.column, line.length));
	}
	assert(startColumn >= 1, "highlight start column is at least 1");
	assert(startColumn <= endColumn, "highlight start precedes or equals end");
	assert(endColumn <= line.length + 1, "highlight end stays within line");

	size_t displayColumn = 1;
	appendExpandedSegment(output, line[0 .. startColumn - 1], displayColumn);
	immutable primaryStartColumn = displayColumn;
	if (endColumn > startColumn) {
		putStyle(output, kindColor);
		putStyle(output, diagnose.diagnostics.Ansi.bold);
		appendExpandedSegment(output, line[startColumn - 1 .. endColumn - 1], displayColumn);
		putStyle(output, diagnose.diagnostics.Ansi.reset);
	}
	immutable primaryEndColumn = displayColumn;
	appendExpandedSegment(output, line[endColumn - 1 .. $], displayColumn);
	put(output, "\n");

	auto annotations = collectMainLineAnnotations(output, diagnostic, file, lineNumber, line);
	scope(exit) fp.dynarray.free(annotations);
	appendUnderlineRow(output, annotations, width, primaryStartColumn, primaryEndColumn, kindColor);
	appendAnnotations(output, annotations, width);
}

private void appendForeignGroup(ref Output output, ref const ForeignGroup group, ref const fp.dynarray.DynamicArray!(diagnose.diagnostics.SourceFile) sourceFiles, size_t width, const(char)[] kindColor) @trusted {
	immutable glyphs = glyphsOf(output.config.charSet);
	appendContinuationRow(output, width);
	put(output, " ");
	putStyle(output, diagnose.diagnostics.Ansi.cyan);
	putStyle(output, diagnose.diagnostics.Ansi.bold);
	put(output, glyphs.topLeft, " <\"", group.file, "\">");
	putStyle(output, diagnose.diagnostics.Ansi.reset);
	put(output, "\n");

	const foreign = diagnose.diagnostics.fileNamed(sourceFiles, group.file);
	if (foreign is null) {
		appendMissingSource(output);
		return;
	}

	fp.dynarray.DynamicArray!size_t lineNumbers;
	scope(exit) fp.dynarray.free(lineNumbers);
	foreach (i; 0 .. fp.dynarray.size(group.annotations))
		pushOrFail(output, lineNumbers, diagnose.diagnostics.resolveInFile(*foreign, group.annotations[i].range).start.line);
	fp.algorithms.sortUnique(lineNumbers);

	size_t previousLine = 0;
	foreach (i; 0 .. fp.dynarray.size(lineNumbers)) {
		immutable lineNumber = lineNumbers[i];
		if (!diagnose.diagnostics.hasLine(*foreign, lineNumber)) continue;
		if (previousLine != 0 && lineNumber > previousLine + 1) appendContinuationRow(output, width);
		previousLine = lineNumber;
		const line = diagnose.diagnostics.lineText(*foreign, lineNumber);
		appendSourceLine(output, lineNumber, width, kindColor);
		size_t displayColumn = 1;
		appendExpandedSegment(output, line, displayColumn);
		put(output, "\n");

		auto annotations = collectForeignLineAnnotations(output, group.annotations, *foreign, lineNumber, line);
		scope(exit) fp.dynarray.free(annotations);
		appendUnderlineRow(output, annotations, width, 1, 1, kindColor);
		appendAnnotations(output, annotations, width);
	}
}

private void appendSourceContext(ref Output output, ref const diagnose.diagnostics.Diagnostic diagnostic, ref const diagnose.diagnostics.SourceFile file, ref const fp.dynarray.DynamicArray!(diagnose.diagnostics.SourceFile) sourceFiles) @trusted {
	const location = diagnose.diagnostics.resolveInFile(file, diagnostic.location);
	immutable startLine = location.start.line;
	immutable endLine = location.end.line;

	fp.dynarray.DynamicArray!size_t lineNumbers;
	scope(exit) fp.dynarray.free(lineNumbers);
	immutable lastLine = std.algorithm.comparison.min(endLine, fp.dynarray.size(file.lineStarts));
	foreach (lineNumber; startLine .. lastLine + 1)
		pushOrFail(output, lineNumbers, lineNumber);
	foreach (i; 0 .. fp.dynarray.size(diagnostic.annotations)) {
		const annotation = &diagnostic.annotations[i];
		const annotationFile = diagnose.source_location.fileOf(annotation.range);
		if (annotationFile.length == 0 || annotationFile == location.file)
			pushOrFail(output, lineNumbers, diagnose.diagnostics.resolveInFile(file, annotation.range).start.line);
	}
	fp.algorithms.sortUnique(lineNumbers);
	foreach (i; 1 .. fp.dynarray.size(lineNumbers))
		assert(lineNumbers[i - 1] < lineNumbers[i], "rendered line numbers are strictly increasing");

	auto groups = collectForeignGroups(output, diagnostic);
	scope(exit) fp.dynarray.free(groups);

	size_t widest = endLine;
	if (fp.dynarray.size(lineNumbers) > 0) widest = std.algorithm.comparison.max(widest, lineNumbers[fp.dynarray.size(lineNumbers) - 1]);
	foreach (ref group; fp.dynarray.slice(groups)) {
		const foreign = diagnose.diagnostics.fileNamed(sourceFiles, group.file);
		foreach (annotation; fp.dynarray.slice(group.annotations)) {
			const range = annotation.range;
			size_t foreignLine = 0;
			if (foreign !is null) foreignLine = diagnose.diagnostics.resolveInFile(*foreign, range).start.line;
			else if (range.kind == diagnose.source_location.LocationKind.lineColumn) foreignLine = range.lineColumn.start.line;
			widest = std.algorithm.comparison.max(widest, foreignLine);
		}
	}
	immutable width = digitCount(widest);
	immutable kindColor = kindStyles[diagnostic.kind].color;
	immutable glyphs = glyphsOf(output.config.charSet);

	size_t previousLine = 0;
	foreach (i; 0 .. fp.dynarray.size(lineNumbers)) {
		immutable lineNumber = lineNumbers[i];
		if (!diagnose.diagnostics.hasLine(file, lineNumber)) continue;
		if (previousLine != 0 && lineNumber > previousLine + 1) appendContinuationRow(output, width);
		previousLine = lineNumber;
		appendMainLine(output, diagnostic, location, file, lineNumber, width, kindColor);
	}
	foreach (ref group; fp.dynarray.slice(groups))
		appendForeignGroup(output, group, sourceFiles, width, kindColor);

	appendContinuationRow(output, width);
	appendContinuationRow(output, width);

	if (fp.string.size(diagnostic.contextMessage) > 0) {
		appendGutter(output, width, " ");
		putStyle(output, diagnose.diagnostics.Ansi.cyan);
		putStyle(output, diagnose.diagnostics.Ansi.bold);
		put(output, glyphs.bottomLeft);
		putStyle(output, diagnose.diagnostics.Ansi.reset);
		put(output, " ", fp.string.slice(diagnostic.contextMessage), "\n");
	}
	if (fp.string.size(diagnostic.note) > 0) {
		appendContinuationRow(output, width);
		appendGutter(output, width, " ");
		putStyle(output, diagnose.diagnostics.Ansi.blue);
		putStyle(output, diagnose.diagnostics.Ansi.bold);
		put(output, "Note:");
		putStyle(output, diagnose.diagnostics.Ansi.reset);
		put(output, " ", fp.string.slice(diagnostic.note), "\n");
	}
}

private void appendHeader(ref Output output, ref const diagnose.diagnostics.Diagnostic diagnostic, const(diagnose.diagnostics.SourceFile)* mainFile) @trusted {
	assert(diagnostic.kind <= diagnose.diagnostics.Kind.max, "diagnostic kind is in range");
	assert(fp.string.size(diagnostic.message) > 0, "diagnostic has a non-empty message");

	immutable style = kindStyles[diagnostic.kind];
	immutable glyphs = glyphsOf(output.config.charSet);
	if (diagnostic.code.length > 0) {
		putStyle(output, diagnose.diagnostics.Ansi.bold);
		putStyle(output, style.color);
		put(output, "[", diagnostic.code, "] ");
	}
	putStyle(output, style.color);
	putStyle(output, diagnose.diagnostics.Ansi.bold);
	put(output, style.name);
	putStyle(output, diagnose.diagnostics.Ansi.reset);
	put(output, ": ");
	putStyle(output, diagnose.diagnostics.Ansi.bold);
	put(output, fp.string.slice(diagnostic.message));
	putStyle(output, diagnose.diagnostics.Ansi.reset);
	put(output, "\n");
	const fileName = diagnose.source_location.fileOf(diagnostic.location);
	if (fileName.length == 0) return;

	put(output, " ");
	putStyle(output, diagnose.diagnostics.Ansi.cyan);
	putStyle(output, diagnose.diagnostics.Ansi.bold);
	if (diagnostic.location.kind == diagnose.source_location.LocationKind.byteRange && mainFile is null) {
		put(output, glyphs.topLeft, " <\"", fileName, "\":@", diagnostic.location.byteRange.startByte);
		if (diagnostic.location.byteRange.startByte != diagnostic.location.byteRange.endByte)
			put(output, "-", diagnostic.location.byteRange.endByte);
		put(output, ">");
		putStyle(output, diagnose.diagnostics.Ansi.reset);
		put(output, "\n");
		return;
	}
	diagnose.source_location.LineColumnRange resolved;
	if (mainFile is null) resolved = diagnostic.location.lineColumn;
	else resolved = diagnose.diagnostics.resolveInFile(*mainFile, diagnostic.location);
	put(output, glyphs.topLeft, " <\"", fileName, "\":", resolved.start.line);
	if (resolved.start.line != resolved.end.line) put(output, "-", resolved.end.line);
	put(output, ":", resolved.start.column);
	if (resolved.start.column != resolved.end.column) put(output, "-", resolved.end.column);
	put(output, ">");
	putStyle(output, diagnose.diagnostics.Ansi.reset);
	put(output, "\n");
}

private void appendDiagnostic(ref Output output, ref const diagnose.diagnostics.Diagnostic diagnostic, ref const fp.dynarray.DynamicArray!(diagnose.diagnostics.SourceFile) sourceFiles) @trusted {
	immutable glyphs = glyphsOf(output.config.charSet);
	const fileName = diagnose.source_location.fileOf(diagnostic.location);
	const mainFile = fileName.length > 0 ? diagnose.diagnostics.fileNamed(sourceFiles, fileName) : null;
	appendHeader(output, diagnostic, mainFile);
	if (fileName.length == 0) {
		if (fp.string.size(diagnostic.note) > 0) {
			put(output, " ");
			putStyle(output, diagnose.diagnostics.Ansi.blue);
			putStyle(output, diagnose.diagnostics.Ansi.bold);
			put(output, "Note:");
			putStyle(output, diagnose.diagnostics.Ansi.reset);
			put(output, " ", fp.string.slice(diagnostic.note), "\n");
		}
		put(output, "\n");
		return;
	}
	if (mainFile !is null) appendSourceContext(output, diagnostic, *mainFile, sourceFiles);
	else appendMissingSource(output);
	put(output, " ");
	putStyle(output, diagnose.diagnostics.Ansi.cyan);
	putStyle(output, diagnose.diagnostics.Ansi.bold);
	put(output, glyphs.bottomLeft);
	putStyle(output, diagnose.diagnostics.Ansi.reset);
	put(output, "\n\n");
}

private void appendCount(ref Output output, size_t count, const(char)[] color, const(char)[] singular, const(char)[] plural) {
	putStyle(output, color);
	putStyle(output, diagnose.diagnostics.Ansi.bold);
	put(output, count, count != 1 ? plural : singular);
	putStyle(output, diagnose.diagnostics.Ansi.reset);
}

private void appendSummary(ref Output output, ref const diagnose.diagnostics.Manager manager) @trusted {
	size_t errors = 0;
	size_t warnings = 0;
	foreach (i; 0 .. fp.dynarray.size(manager.diagnostics)) {
		if (manager.diagnostics[i].kind == diagnose.diagnostics.Kind.error) ++errors;
		else if (manager.diagnostics[i].kind == diagnose.diagnostics.Kind.warning) ++warnings;
	}
	assert((errors > 0) == diagnose.diagnostics.hasErrors(manager), "error count agrees with hasErrors");
	if (errors == 0 && warnings == 0) return;

	putStyle(output, diagnose.diagnostics.Ansi.bold);
	if (errors > 0) appendCount(output, errors, diagnose.diagnostics.Ansi.red, " error", " errors");
	if (errors > 0 && warnings > 0) {
		putStyle(output, diagnose.diagnostics.Ansi.bold);
		put(output, ", ");
		putStyle(output, diagnose.diagnostics.Ansi.reset);
	}
	if (warnings > 0) appendCount(output, warnings, diagnose.diagnostics.Ansi.yellow, " warning", " warnings");
	putStyle(output, diagnose.diagnostics.Ansi.bold);
	put(output, " generated.");
	putStyle(output, diagnose.diagnostics.Ansi.reset);
	put(output, "\n");
}


// --- tests -------------------------------------------------------------------

version(unittest) {
	static import fp.testing;

	// `Range` is a `LineColumnRange`, `ByteRange` or `Location`.
	private diagnose.diagnostics.Diagnostic makeDiagnostic(Range)(diagnose.diagnostics.Kind kind, const(char)[] message, Range location) {
		diagnose.diagnostics.Diagnostic diagnostic;
		diagnostic.kind = kind;
		diagnostic.message = fp.string.clone(message).get;
		assert(fp.string.size(diagnostic.message) == message.length, "test message allocation succeeds");
		static if (is(Range == diagnose.source_location.Location)) diagnostic.location = location;
		else diagnostic.location = diagnose.source_location.Location(location);
		return diagnostic;
	}

	// `Range` is a `LineColumnRange`, `ByteRange` or `Location`.
	private diagnose.diagnostics.Diagnostic.Annotation makeAnnotation(Range)(Range range, const(char)[] message, const(char)[] color = diagnose.diagnostics.Ansi.magenta) {
		diagnose.diagnostics.Diagnostic.Annotation annotation;
		static if (is(Range == diagnose.source_location.Location)) annotation.range = range;
		else annotation.range = diagnose.source_location.Location(range);
		annotation.color = color;
		annotation.message = fp.string.clone(message).get;
		assert(fp.string.size(annotation.message) == message.length, "test annotation allocation succeeds");
		return annotation;
	}

	private void pushTo(ref diagnose.diagnostics.Manager manager, diagnose.diagnostics.Diagnostic diagnostic) {
		assert(diagnose.diagnostics.push(manager, diagnostic) !is null, "test diagnostic pushes");
	}

	private fp.testing.ScratchFile openScratch() {
		auto scratch = fp.testing.openScratchFile();
		assert(!scratch.isNull, "scratch file opens");
		return scratch.get;
	}

	private size_t printedLength(ref const fp.testing.ScratchFile scratch) {
		auto read = fp.io.readFile(fp.string.slice(scratch.path));
		assert(!read.isNull, "scratch file reads back");
		scope(exit) fp.string.free(read.get);
		return fp.string.size(read.get);
	}

	private bool renders(ref const diagnose.diagnostics.Manager manager, const(char)[] needle, RenderConfig config = RenderConfig.init) {
		auto rendered = render(manager, config);
		assert(!rendered.isNull, "render succeeds");
		scope(exit) fp.string.free(rendered.get);
		return fp.string.contains(rendered.get, needle, 0);
	}
}

@system unittest {
	assert(digitCount(0) == 1, "zero has one digit");
	assert(digitCount(9) == 1, "nine has one digit");
	assert(digitCount(10) == 2, "ten has two digits");
	assert(digitCount(999) == 3, "999 has three digits");
	assert(digitCount(1000) == 4, "1000 has four digits");

	assert(byteColumnToDisplayColumn("abc", 1, 4) == 1, "first ASCII column is 1");
	assert(byteColumnToDisplayColumn("abc", 3, 4) == 3, "third ASCII column is 3");
	assert(byteColumnToDisplayColumn("\tx", 2, 4) == 5, "leading tab advances to column 5");
	assert(byteColumnToDisplayColumn("ab\tx", 4, 4) == 5, "mid-stop tab aligns to next 4-column stop");
	assert(byteColumnToDisplayColumn("éx", 3, 4) == 2, "two-byte narrow character has width 1");
	assert(byteColumnToDisplayColumn("€x", 4, 4) == 2, "three-byte narrow character has width 1");
	assert(byteColumnToDisplayColumn("\U0001F600x", 5, 4) == 3, "emoji has width 2");
	assert(byteColumnToDisplayColumn("中x", 4, 4) == 3, "CJK character has width 2");
	assert(byteColumnToDisplayColumn("中中x", 7, 4) == 5, "two CJK characters have width 4");
	assert(byteColumnToDisplayColumn("e\u0301x", 4, 4) == 2, "combining accent has width 0");
	assert(byteColumnToDisplayColumn("é", 3, 4) == 2, "column past end stops at last codepoint");
	assert(byteColumnToDisplayColumn("\xFF\xFEx", 3, 4) == 3, "invalid UTF-8 bytes count as width 1");
}

@system unittest {
	// Empty manager renders as a valid empty string and prints 0 bytes.
	diagnose.diagnostics.Manager empty;
	scope(exit) diagnose.diagnostics.free(empty);
	auto rendered = render(empty);
	assert(!rendered.isNull, "empty manager does not return null Nullable");
	scope(exit) fp.string.free(rendered.get);
	assert(fp.string.size(rendered.get) == 0, "empty manager renders zero bytes");
	auto scratch = openScratch();
	scope(exit) fp.testing.free(scratch);
	assert(printAll(empty, scratch.descriptor), "printAll succeeds on empty manager");
	assert(printedLength(scratch) == 0, "empty manager writes zero bytes");
}

@system unittest {
	// Every kind with optional string codes.
	diagnose.diagnostics.Manager manager;
	scope(exit) diagnose.diagnostics.free(manager);
	assert(diagnose.diagnostics.addSource(manager, "k.c", "line one\nline two\n"), "source registers");
	static immutable diagnose.diagnostics.Kind[diagnose.diagnostics.Kind.max + 1] kinds = [
		diagnose.diagnostics.Kind.info,
		diagnose.diagnostics.Kind.note,
		diagnose.diagnostics.Kind.warning,
		diagnose.diagnostics.Kind.error,
	];
	static immutable string[kinds.length] codes = ["I001", "N002", "W003", "WF-Term"];
	foreach (i, kind; kinds) {
		diagnose.diagnostics.Diagnostic diagnostic = makeDiagnostic(kind, "msg", diagnose.source_location.LineColumnRange("k.c", diagnose.source_location.LineColumn(1, 1), diagnose.source_location.LineColumn(1, 5)));
		diagnostic.code = codes[i];
		pushTo(manager, diagnostic);
	}
	static immutable string[11] needles = ["[I001]", "[N002]", "[W003]", "[WF-Term]", "Info", "Note", "Warning", "Error", "1 error", "1 warning", ", "];
	foreach (needle; needles)
		assert(renders(manager, needle), "rendered output names each severity, code and count");
}

@system unittest {
	// Plural errors with no warnings against an unregistered file.
	diagnose.diagnostics.Manager manager;
	scope(exit) diagnose.diagnostics.free(manager);
	foreach (i; 0 .. 2)
		pushTo(manager, makeDiagnostic(diagnose.diagnostics.Kind.error, "bad", diagnose.source_location.LineColumnRange("missing.c", diagnose.source_location.LineColumn(1, 1), diagnose.source_location.LineColumn(1, 1))));
	assert(renders(manager, "2 errors"), "plural error summary renders");
	assert(!renders(manager, "warning"), "no warning summary when count is zero");
	assert(renders(manager, "(source not available)"), "missing source notice renders");
}

@system unittest {
	// No location: only the headline and closing note, with no source box.
	diagnose.diagnostics.Manager manager;
	scope(exit) diagnose.diagnostics.free(manager);
	diagnose.diagnostics.Diagnostic diagnostic = makeDiagnostic(diagnose.diagnostics.Kind.error, "cannot read missing.c", diagnose.source_location.LineColumnRange.init);
	diagnostic.note = fp.string.clone("check the path").get;
	pushTo(manager, diagnostic);
	static immutable string[4] needles = ["cannot read missing.c", "Note:", "check the path", "1 error"];
	foreach (needle; needles)
		assert(renders(manager, needle), "unlocated diagnostic renders headline and note");
	assert(!renders(manager, "┌─"), "unlocated diagnostic omits top border");
	assert(!renders(manager, "└─"), "unlocated diagnostic omits bottom border");
	assert(!renders(manager, "(source not available)"), "unlocated diagnostic omits missing source notice");
}

@system unittest {
	// Plural warnings with no errors.
	diagnose.diagnostics.Manager manager;
	scope(exit) diagnose.diagnostics.free(manager);
	foreach (i; 0 .. 3)
		pushTo(manager, makeDiagnostic(diagnose.diagnostics.Kind.warning, "careful", diagnose.source_location.LineColumnRange("missing.c", diagnose.source_location.LineColumn(1, 1), diagnose.source_location.LineColumn(1, 1))));
	assert(renders(manager, "3 warnings"), "plural warning summary renders");
	assert(!renders(manager, "error"), "no error summary when count is zero");
}

@system unittest {
	// Span underlines, tabs, line gaps, plain-text mode, and ASCII mode.
	diagnose.diagnostics.Manager manager;
	scope(exit) diagnose.diagnostics.free(manager);
	assert(diagnose.diagnostics.addSource(manager, "m.c", "\tint main() {\n\treturn 0;\n\n\n\n\n\n\n\n}"), "tabbed source registers");
	diagnose.diagnostics.Diagnostic diagnostic = makeDiagnostic(diagnose.diagnostics.Kind.error, "bad name", diagnose.source_location.LineColumnRange("m.c", diagnose.source_location.LineColumn(1, 6), diagnose.source_location.LineColumn(1, 10)));
	assert(fp.dynarray.pushBack(diagnostic.annotations, makeAnnotation(diagnose.source_location.LineColumnRange("", diagnose.source_location.LineColumn(1, 2), diagnose.source_location.LineColumn(1, 5)), "type", diagnose.diagnostics.Ansi.green)), "first span pushes");
	assert(fp.dynarray.pushBack(diagnostic.annotations, makeAnnotation(diagnose.source_location.LineColumnRange("m.c", diagnose.source_location.LineColumn(1, 6), diagnose.source_location.LineColumn(1, 10)), "here")), "second span pushes");
	assert(fp.dynarray.pushBack(diagnostic.annotations, makeAnnotation(diagnose.source_location.LineColumnRange("", diagnose.source_location.LineColumn(1, 0), diagnose.source_location.LineColumn(1, 0)), "eol", diagnose.diagnostics.Ansi.cyan)), "eol point pushes");
	assert(fp.dynarray.pushBack(diagnostic.annotations, makeAnnotation(diagnose.source_location.LineColumnRange("", diagnose.source_location.LineColumn(2, 2), diagnose.source_location.LineColumn(2, 8)), "returns")), "line 2 span pushes");
	assert(fp.dynarray.pushBack(diagnostic.annotations, makeAnnotation(diagnose.source_location.LineColumnRange("", diagnose.source_location.LineColumn(10, 1), diagnose.source_location.LineColumn(10, 2)), "closing")), "line 10 span pushes");
	pushTo(manager, diagnostic);

	static immutable string[8] unicodeNeedles = ["type", "here", "eol", "closing", "┬──", "┬───", diagnose.diagnostics.Ansi.bold ~ " 1 │", diagnose.diagnostics.Ansi.bold ~ "10 │"];
	foreach (needle; unicodeNeedles)
		assert(renders(manager, needle), "Unicode render draws spans and aligned gutter");
	assert(!renders(manager, "\t"), "tabs in source lines are expanded to spaces");
	assert(!renders(manager, diagnose.diagnostics.Ansi.bold ~ "    return 0;"), "lines outside location are not bolded");

	immutable plainAscii = RenderConfig(4, ColorMode.plain, CharSet.ascii);
	assert(!renders(manager, "\033[", plainAscii), "plain mode emits no ANSI escapes");
	assert(renders(manager, "+- <\"m.c\":1:6-10>", plainAscii), "ASCII mode uses +- border");
	assert(renders(manager, "^^^^", plainAscii), "ASCII mode draws caret underlines");
	assert(renders(manager, "`- here", plainAscii), "ASCII mode uses `- connector");
	assert(renders(manager, " :\n", plainAscii), "ASCII mode draws gap indicator");
}

@system unittest {
	// Plain mode underlines the primary location even without annotations on that line.
	diagnose.diagnostics.Manager manager;
	scope(exit) diagnose.diagnostics.free(manager);
	assert(diagnose.diagnostics.addSource(manager, "p.c", "let x = 42;\n"), "plain-mode source registers");
	pushTo(manager, makeDiagnostic(diagnose.diagnostics.Kind.error, "bad value", diagnose.source_location.LineColumnRange("p.c", diagnose.source_location.LineColumn(1, 9), diagnose.source_location.LineColumn(1, 11))));
	immutable plainAscii = RenderConfig(4, ColorMode.plain, CharSet.ascii);
	assert(renders(manager, "^^", plainAscii), "plain mode underlines unannotated primary span");
}

@system unittest {
	// Overlapping spans, multi-line span annotations, reversed/out-of-bounds locations, and line 0.
	diagnose.diagnostics.Manager manager;
	scope(exit) diagnose.diagnostics.free(manager);
	assert(diagnose.diagnostics.addSource(manager, "z.c", "abcde\nfgh"), "overlap source registers");
	diagnose.diagnostics.Diagnostic overlap = makeDiagnostic(diagnose.diagnostics.Kind.note, "overlap", diagnose.source_location.LineColumnRange("z.c", diagnose.source_location.LineColumn(1, 1), diagnose.source_location.LineColumn(2, 3)));
	assert(fp.dynarray.pushBack(overlap.annotations, makeAnnotation(diagnose.source_location.LineColumnRange("", diagnose.source_location.LineColumn(1, 1), diagnose.source_location.LineColumn(2, 2)), "outer", diagnose.diagnostics.Ansi.cyan)), "outer span pushes");
	assert(fp.dynarray.pushBack(overlap.annotations, makeAnnotation(diagnose.source_location.LineColumnRange("", diagnose.source_location.LineColumn(1, 2), diagnose.source_location.LineColumn(1, 4)), "inner", diagnose.diagnostics.Ansi.magenta)), "inner span pushes");
	pushTo(manager, overlap);
	pushTo(manager, makeDiagnostic(diagnose.diagnostics.Kind.note, "at eof", diagnose.source_location.LineColumnRange("z.c", diagnose.source_location.LineColumn(1, 6), diagnose.source_location.LineColumn(1, 6))));
	pushTo(manager, makeDiagnostic(diagnose.diagnostics.Kind.note, "past eol", diagnose.source_location.LineColumnRange("z.c", diagnose.source_location.LineColumn(1, 9), diagnose.source_location.LineColumn(1, 12))));
	diagnose.diagnostics.Diagnostic reversed = makeDiagnostic(diagnose.diagnostics.Kind.note, "reversed", diagnose.source_location.LineColumnRange("z.c", diagnose.source_location.LineColumn(1, 3), diagnose.source_location.LineColumn(1, 2)));
	assert(fp.dynarray.pushBack(reversed.annotations, makeAnnotation(diagnose.source_location.LineColumnRange("", diagnose.source_location.LineColumn(0, 1), diagnose.source_location.LineColumn(0, 1)), "nowhere")), "line 0 annotation pushes");
	pushTo(manager, reversed);
	assert(renders(manager, "outer"), "overlapping outer annotation renders");
	assert(renders(manager, "inner"), "overlapping inner annotation renders");
	assert(renders(manager, "past eol"), "past-eol diagnostic renders");
	assert(!renders(manager, "nowhere"), "line 0 annotation is skipped");
}

@system unittest {
	// Location past end of file and lone CR line breaks.
	diagnose.diagnostics.Manager manager;
	scope(exit) diagnose.diagnostics.free(manager);
	assert(diagnose.diagnostics.addSource(manager, "big.c", "a\nb\nc"), "short source registers");
	pushTo(manager, makeDiagnostic(diagnose.diagnostics.Kind.warning, "out of range", diagnose.source_location.LineColumnRange("big.c", diagnose.source_location.LineColumn(1, 1), diagnose.source_location.LineColumn(10, 1))));
	assert(renders(manager, "c" ~ diagnose.diagnostics.Ansi.reset ~ "\n"), "location clamps to last line of file");

	assert(diagnose.diagnostics.addSource(manager, "cr.c", "first\rsecond\rthird"), "CR source registers");
	pushTo(manager, makeDiagnostic(diagnose.diagnostics.Kind.error, "cr error", diagnose.source_location.LineColumnRange("cr.c", diagnose.source_location.LineColumn(2, 1), diagnose.source_location.LineColumn(2, 7))));
	assert(renders(manager, "second"), "lone CR line renders");
	assert(!renders(manager, "first"), "unreferenced CR line is omitted");
}

@system unittest {
	// Foreign files with gaps, missing source, out-of-range lines, context message, and closing note.
	diagnose.diagnostics.Manager manager;
	scope(exit) diagnose.diagnostics.free(manager);
	assert(diagnose.diagnostics.addSource(manager, "main.c", "main line\n"), "main source registers");
	assert(diagnose.diagnostics.addSource(manager, "other.c", "other line one\n\nother line three\n"), "foreign source registers");
	diagnose.diagnostics.Diagnostic diagnostic = makeDiagnostic(diagnose.diagnostics.Kind.error, "cross-file", diagnose.source_location.LineColumnRange("main.c", diagnose.source_location.LineColumn(1, 1), diagnose.source_location.LineColumn(1, 5)));
	diagnostic.contextMessage = fp.string.clone("in this expression").get;
	diagnostic.note = fp.string.clone("try casting instead").get;
	assert(fp.dynarray.pushBack(diagnostic.annotations, makeAnnotation(diagnose.source_location.LineColumnRange("other.c", diagnose.source_location.LineColumn(1, 1), diagnose.source_location.LineColumn(1, 6)), "first", diagnose.diagnostics.Ansi.blue)), "first foreign annotation pushes");
	assert(fp.dynarray.pushBack(diagnostic.annotations, makeAnnotation(diagnose.source_location.LineColumnRange("other.c", diagnose.source_location.LineColumn(3, 1), diagnose.source_location.LineColumn(3, 6)), "second", diagnose.diagnostics.Ansi.blue)), "second foreign annotation pushes");
	assert(fp.dynarray.pushBack(diagnostic.annotations, makeAnnotation(diagnose.source_location.LineColumnRange("missing.c", diagnose.source_location.LineColumn(1, 1), diagnose.source_location.LineColumn(1, 2)), "third", diagnose.diagnostics.Ansi.blue)), "missing foreign annotation pushes");
	assert(fp.dynarray.pushBack(diagnostic.annotations, makeAnnotation(diagnose.source_location.LineColumnRange("other.c", diagnose.source_location.LineColumn(99, 1), diagnose.source_location.LineColumn(99, 2)), "fourth", diagnose.diagnostics.Ansi.blue)), "out-of-range foreign annotation pushes");
	pushTo(manager, diagnostic);
	static immutable string[8] needles = ["other.c", "missing.c", "first", "second", "(source not available)", "in this expression", "try casting instead", "Note:"];
	foreach (needle; needles)
		assert(renders(manager, needle), "cross-file diagnostic renders all sections");
	assert(!renders(manager, "fourth"), "out-of-range foreign annotation is omitted");
}

@system unittest {
	// ByteRange diagnostics: resolved against registered sources, and formatted as @start-end when source is missing.
	diagnose.diagnostics.Manager manager;
	scope(exit) diagnose.diagnostics.free(manager);
	assert(diagnose.diagnostics.addSource(manager, "bytes.c", "let a = 1;\nlet b = a;\n"), "byte source registers");
	assert(diagnose.diagnostics.addSource(manager, "def.c", "const x = 0;\n"), "foreign byte source registers");

	diagnose.diagnostics.Diagnostic located = makeDiagnostic(diagnose.diagnostics.Kind.error, "byte span", diagnose.source_location.Location(diagnose.source_location.ByteRange("bytes.c", 19, 20)));
	assert(fp.dynarray.pushBack(located.annotations, makeAnnotation(diagnose.source_location.Location(diagnose.source_location.ByteRange("", 4, 5)), "bound here", diagnose.diagnostics.Ansi.cyan)), "main byte annotation pushes");
	assert(fp.dynarray.pushBack(located.annotations, makeAnnotation(diagnose.source_location.Location(diagnose.source_location.ByteRange("def.c", 6, 7)), "foreign byte", diagnose.diagnostics.Ansi.blue)), "foreign byte annotation pushes");
	pushTo(manager, located);

	pushTo(manager, makeDiagnostic(diagnose.diagnostics.Kind.error, "missing bytes", diagnose.source_location.Location(diagnose.source_location.ByteRange("missing.c", 42, 48))));
	pushTo(manager, makeDiagnostic(diagnose.diagnostics.Kind.note, "missing point", diagnose.source_location.Location(diagnose.source_location.ByteRange("missing.c", 10, 10))));

	immutable plainAscii = RenderConfig(4, ColorMode.plain, CharSet.ascii);
	assert(renders(manager, "+- <\"bytes.c\":2:9-10>", plainAscii), "registered ByteRange resolves to line and column in header");
	assert(renders(manager, "bound here", plainAscii), "main ByteRange annotation renders");
	assert(renders(manager, "foreign byte", plainAscii), "foreign ByteRange annotation renders");
	assert(renders(manager, "+- <\"missing.c\":@42-48>", plainAscii), "unregistered ByteRange formats as @start-end");
	assert(renders(manager, "+- <\"missing.c\":@10>", plainAscii), "unregistered empty ByteRange collapses to @offset");
}

@system unittest {
	// Allocation refusal sweep: render returns null and printAll writes nothing until allocations suffice.
	diagnose.diagnostics.Manager manager;
	scope(exit) diagnose.diagnostics.free(manager);
	assert(diagnose.diagnostics.addSource(manager, "main.c", "int x = y;\n"), "refusal main source registers");
	assert(diagnose.diagnostics.addSource(manager, "other.c", "int y;\n"), "refusal foreign source registers");
	diagnose.diagnostics.Diagnostic diagnostic = makeDiagnostic(diagnose.diagnostics.Kind.error, "mismatch", diagnose.source_location.LineColumnRange("main.c", diagnose.source_location.LineColumn(1, 9), diagnose.source_location.LineColumn(1, 10)));
	diagnostic.code = "E001";
	diagnostic.contextMessage = fp.string.clone("in this declaration").get;
	diagnostic.note = fp.string.clone("declare it first").get;
	assert(fp.dynarray.pushBack(diagnostic.annotations, makeAnnotation(diagnose.source_location.LineColumnRange("", diagnose.source_location.LineColumn(1, 5), diagnose.source_location.LineColumn(1, 6)), "declared here")), "first refusal annotation pushes");
	assert(fp.dynarray.pushBack(diagnostic.annotations, makeAnnotation(diagnose.source_location.LineColumnRange("other.c", diagnose.source_location.LineColumn(1, 5), diagnose.source_location.LineColumn(1, 6)), "and here")), "second refusal annotation pushes");
	assert(fp.dynarray.pushBack(diagnostic.annotations, makeAnnotation(diagnose.source_location.LineColumnRange("third.c", diagnose.source_location.LineColumn(1, 1), diagnose.source_location.LineColumn(1, 2)), "and there")), "third refusal annotation pushes");
	pushTo(manager, diagnostic);

	auto expected = render(manager).get;
	scope(exit) fp.string.free(expected);

	auto scratch = openScratch();
	scope(exit) fp.testing.free(scratch);
	for (size_t budget = 0;; ++budget) {
		auto previous = fp.testing.limitAllocations(budget);
		auto rendered = render(manager);
		fp.testing.restoreAllocator(previous);
		if (!rendered.isNull) {
			assert(fp.string.equal(rendered.get, expected), "successful render matches full output");
			fp.string.free(rendered.get);
			break;
		}
		previous = fp.testing.limitAllocations(budget);
		assert(!printAll(manager, scratch.descriptor), "printAll returns false on allocation refusal");
		fp.testing.restoreAllocator(previous);
		assert(printedLength(scratch) == 0, "refused printAll writes zero bytes");
	}
	assert(!printAll(manager, fp.io.Descriptor.init), "printAll returns false on invalid descriptor");
	assert(printAll(manager, scratch.descriptor), "printAll succeeds on scratch descriptor");
	assert(printedLength(scratch) == fp.string.size(expected), "printAll writes full rendered length");
}

@system unittest {
	// Seeded fuzz test: random sources, LineColumnRange/ByteRange locations, and span annotations always render cleanly and handle allocation refusals.
	static immutable string[6] pieces = ["int x = y;", "", "\tλ → \"text\"", "a", "    return 0;  ", "é"];
	static immutable string[3] breaks = ["\n", "\r\n", "\r"];
	static immutable string[3] names = ["a.c", "b.c", "missing.c"];
	static immutable size_t[4] far = [0, size_t.max, size_t.max - 1, size_t.max / 2];
	auto random = fp.algorithms.createRandom(2026);
	size_t pick(size_t within) {
		if (fp.algorithms.randomChance(random, 1, 6)) return far[fp.algorithms.randomBelow(random, far.length)];
		return fp.algorithms.randomBelow(random, within + 3);
	}
	diagnose.source_location.Location pickLocation(const(char)[] file) {
		if (fp.algorithms.randomChance(random, 1, 3)) {
			immutable first = pick(40);
			immutable second = pick(40);
			immutable startByte = std.algorithm.comparison.min(first, second);
			immutable endByte = std.algorithm.comparison.max(first, second);
			return diagnose.source_location.Location(diagnose.source_location.ByteRange(file, startByte, endByte));
		}
		immutable firstLine = pick(6);
		immutable lastLine = pick(6);
		immutable start = diagnose.source_location.LineColumn(std.algorithm.comparison.min(firstLine, lastLine), pick(16));
		immutable end = diagnose.source_location.LineColumn(std.algorithm.comparison.max(firstLine, lastLine), pick(16));
		return diagnose.source_location.Location(diagnose.source_location.LineColumnRange(file, start, end));
	}
	size_t refusals = 0;
	foreach (round; 0 .. 300) {
		fp.string.String[2] sources;
		scope(exit) foreach (ref source; sources) fp.string.free(source);
		diagnose.diagnostics.Manager manager;
		scope(exit) diagnose.diagnostics.free(manager);
		foreach (fileIndex; 0 .. 2) {
			immutable lines = fp.algorithms.randomBelow(random, 6);
			foreach (line; 0 .. lines) {
				assert(fp.string.concatenate(sources[fileIndex], pieces[fp.algorithms.randomBelow(random, pieces.length)]), "random line piece appends");
				assert(fp.string.concatenate(sources[fileIndex], breaks[fp.algorithms.randomBelow(random, breaks.length)]), "random line break appends");
			}
			assert(diagnose.diagnostics.addSource(manager, names[fileIndex], fp.string.slice(sources[fileIndex])), "random source registers");
		}
		immutable count = 1 + fp.algorithms.randomBelow(random, 3);
		foreach (diagnosticIndex; 0 .. count) {
			const file = fp.algorithms.randomChance(random, 1, 8) ? "" : names[fp.algorithms.randomBelow(random, names.length)];
			diagnose.diagnostics.Diagnostic diagnostic = makeDiagnostic(cast(diagnose.diagnostics.Kind) fp.algorithms.randomBelow(random, diagnose.diagnostics.Kind.max + 1), "the message", pickLocation(file));
			foreach (annotationIndex; 0 .. fp.algorithms.randomBelow(random, 4)) {
				const where = fp.algorithms.randomChance(random, 1, 2) ? "" : names[fp.algorithms.randomBelow(random, names.length)];
				assert(fp.dynarray.pushBack(diagnostic.annotations, makeAnnotation(pickLocation(where), "noted")), "random annotation pushes");
			}
			if (fp.algorithms.randomChance(random, 1, 3)) diagnostic.note = fp.string.clone("a note").get;
			pushTo(manager, diagnostic);
		}
		immutable color = fp.algorithms.randomChance(random, 1, 2) ? ColorMode.ansi : ColorMode.plain;
		immutable charSet = fp.algorithms.randomChance(random, 1, 2) ? CharSet.unicode : CharSet.ascii;
		immutable tabWidth = 1 + fp.algorithms.randomBelow(random, maxTabWidth);
		immutable config = RenderConfig(tabWidth, color, charSet);
		assert(renders(manager, "the message", config), "random diagnostic renders");

		immutable previous = fp.testing.limitAllocations(fp.algorithms.randomBelow(random, 12));
		auto rationed = render(manager, config);
		fp.testing.restoreAllocator(previous);
		if (rationed.isNull) {
			++refusals;
		} else {
			assert(fp.string.contains(rationed.get, "the message", 0), "rationed render contains headline");
			fp.string.free(rationed.get);
		}
	}
	assert(refusals > 30, "seeded fuzz triggered allocation refusals");
}
