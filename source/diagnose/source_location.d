/// Positions within source text, represented as 1-based line/column pairs or byte offsets, along with conversions between them.
module diagnose.source_location;

static import fp.algorithms;
static import fp.lifecycle;
static import fp.pointer;
static import fp.rope;
static import fp.string;
static import fp.string.ascii;
static import fp.string.numbers;
static import std.typecons;

@nogc nothrow:


// --- public types ------------------------------------------------------------

/// A 1-based line and byte column within some source text.
///
/// Examples:
/// ---
/// immutable pair = LineColumn(2, 5);
/// assert(pair.line == 2);
/// assert(pair.column == 5);
/// ---
struct LineColumn {
	size_t line = 1; /// The 1-based line number.
	size_t column = 1; /// The 1-based byte column within `line`.
}

/// A file name and a half-open byte range (`[startByte, endByte)`) within its source text.
///
/// Examples:
/// ---
/// immutable span = ByteRange("a.c", 4, 7);
/// assert(span.file == "a.c");
/// assert(span.endByte - span.startByte == 3);
/// ---
struct ByteRange {
	const(char)[] file; /// The file's name, as registered with a `diagnose.diagnostics.Manager`.
	size_t startByte; /// The byte offset where the range starts.
	size_t endByte; /// The byte offset one past where the range ends.
}

/// A file name and a 1-based line/column range within it, ready to display.
///
/// Examples:
/// ---
/// immutable range = LineColumnRange("a.c", LineColumn(2, 1), LineColumn(2, 4));
/// assert(range.file == "a.c");
/// assert(range.start.line == 2);
/// ---
struct LineColumnRange {
	const(char)[] file; /// The file's name, as registered with a `diagnose.diagnostics.Manager`.
	LineColumn start; /// Where the range starts.
	LineColumn end; /// Where the range ends.
}

/// Which representation a `Location` stores.
///
/// Examples:
/// ---
/// assert(LocationKind.lineColumn != LocationKind.byteRange);
/// ---
enum LocationKind : ubyte {
	lineColumn, /// Explicit 1-based `LineColumnRange`.
	byteRange, /// Half-open `ByteRange`, resolved lazily against source text.
}

/// A source span stored as either a `LineColumnRange` or a `ByteRange`.
///
/// Examples:
/// ---
/// const byLine = Location(LineColumnRange("a.c", LineColumn(1, 1), LineColumn(1, 4)));
/// const byByte = Location(ByteRange("a.c", 0, 3));
/// assert(byLine.kind == LocationKind.lineColumn);
/// assert(byByte.kind == LocationKind.byteRange);
/// ---
struct Location {
	union {
		LineColumnRange lineColumn; /// Active when `kind == LocationKind.lineColumn`.
		ByteRange byteRange; /// Active when `kind == LocationKind.byteRange`.
	}
	LocationKind kind = LocationKind.lineColumn; /// Which union member is active.

	/// Wraps a `LineColumnRange` in a `Location`.
	///
	/// Params:
	///   range = 1-based line/column range to store.
	this(LineColumnRange range) @nogc nothrow {
		lineColumn = range;
		kind = LocationKind.lineColumn;
	}

	/// Wraps a `ByteRange` in a `Location`.
	///
	/// Params:
	///   range = Half-open byte range to store.
	this(ByteRange range) @nogc nothrow {
		byteRange = range;
		kind = LocationKind.byteRange;
	}

	/// Reports whether two locations hold the same variant and equal ranges.
	///
	/// Params:
	///   other = Location to compare with.
	///
	/// Returns: True if both have the same `kind` and equal active ranges.
	///
	/// Examples:
	/// ---
	/// const left = Location(ByteRange("a.c", 0, 3));
	/// const right = Location(ByteRange("a.c", 0, 3));
	/// assert(left == right);
	/// assert(left != Location(LineColumnRange("a.c", LineColumn(1, 1), LineColumn(1, 4))));
	/// ---
	bool opEquals(const Location other) const @nogc nothrow @trusted {
		if (kind != other.kind) return false;
		if (kind == LocationKind.byteRange) return byteRange == other.byteRange;
		return lineColumn == other.lineColumn;
	}

	/// Hashes the active variant and its fields so equal locations hash identically.
	///
	/// Returns: Content hash of the active range and `kind`.
	///
	/// Examples:
	/// ---
	/// const left = Location(ByteRange("a.c", 0, 3));
	/// const right = Location(ByteRange("a.c", 0, 3));
	/// assert(left.toHash() == right.toHash());
	/// ---
	size_t toHash() const @nogc nothrow @trusted {
		immutable hash = fp.algorithms.combine(fp.algorithms.chainStart, fp.lifecycle.contentHash(kind));
		if (kind == LocationKind.byteRange) return cast(size_t) fp.algorithms.combine(hash, fp.lifecycle.contentHash(byteRange));
		return cast(size_t) fp.algorithms.combine(hash, fp.lifecycle.contentHash(lineColumn));
	}
}


// --- location queries and invariants -----------------------------------------

/// Returns the file name stored in `location`, regardless of which variant is active.
///
/// Params:
///   location = Source location to inspect.
///
/// Returns: Borrowed file name slice, or empty if unlocated.
///
/// Examples:
/// ---
/// assert(fileOf(Location(ByteRange("a.c", 0, 2))) == "a.c");
/// assert(fileOf(Location(LineColumnRange("b.c", LineColumn(1, 1), LineColumn(1, 2)))) == "b.c");
/// ---
const(char)[] fileOf(Location location) {
	assert(location.kind <= LocationKind.max, "location kind is in range");

	return location.kind == LocationKind.byteRange ? location.byteRange.file : location.lineColumn.file;
}

/// Checks that `location` has a valid `LocationKind` and does not end before it starts.
///
/// Params:
///   location = Source location to validate.
///
/// Returns: True if all invariants hold.
///
/// Examples:
/// ---
/// assert(validateInvariants(Location(ByteRange("a.c", 2, 5))));
/// assert(!validateInvariants(Location(ByteRange("a.c", 5, 2))));
/// ---
bool validateInvariants(const Location location) {
	if (location.kind > LocationKind.max) return false;
	if (location.kind == LocationKind.byteRange) return location.byteRange.startByte <= location.byteRange.endByte;
	return location.lineColumn.start.line <= location.lineColumn.end.line;
}


// --- offset and line/column conversions --------------------------------------

/// Converts a 1-based `LineColumn` into its byte offset in `source`, which may be one past the end.
///
/// Params:
///   pair = 1-based line and byte column lying within `source`.
///   source = Full source text.
///
/// Returns: Byte offset in `source` corresponding to `pair`.
///
/// Examples:
/// ---
/// assert(byteOffset(LineColumn(2, 1), "abc\ndef") == 4);
/// assert(byteOffset(LineColumn(2, 4), "abc\ndef") == 7);
/// ---
size_t byteOffset(LineColumn pair, const(char)[] source) {
	assert(pair.line >= 1, "lines count from 1");
	assert(pair.column >= 1, "columns count from 1");

	immutable lineStart = pair.line <= 1 ? 0 : fp.string.lineStart(source, pair.line - 1);

	assert(lineStart != fp.pointer.notFound, "line lies within source");
	assert(lineStart + pair.column - 1 <= source.length, "column lies within source");
	return lineStart + pair.column - 1;
}

/// Converts a 1-based `LineColumn` into its byte offset in the rope `text` in O(log n) time, which may be one past the end.
///
/// Params:
///   pair = 1-based line and byte column lying within `text`.
///   text = Source text stored in a rope.
///
/// Returns: Byte offset in `text` corresponding to `pair`.
///
/// Examples:
/// ---
/// static import fp.rope;
/// auto text = fp.rope.create("abc\ndef").get;
/// scope(exit) fp.rope.free(text);
/// assert(byteOffset(LineColumn(2, 1), text) == 4);
/// assert(byteOffset(LineColumn(2, 4), text) == 7);
/// ---
size_t byteOffset(LineColumn pair, const fp.rope.Rope text) {
	assert(pair.line >= 1, "lines count from 1");
	assert(pair.column >= 1, "columns count from 1");

	immutable lineStart = fp.rope.lineStart(text, pair.line - 1);

	assert(lineStart != fp.pointer.notFound, "line lies within rope");
	assert(lineStart + pair.column - 1 <= fp.rope.size(text), "column lies within rope");
	return lineStart + pair.column - 1;
}

/// Finds the 1-based line and byte column of byte offset `at` in `source`.
///
/// Params:
///   source = Full source text.
///   at = Byte offset within `source`, at most `source.length`.
///
/// Returns: 1-based line and byte column at offset `at`.
///
/// Examples:
/// ---
/// assert(lineColumn("abc\ndef", 5) == LineColumn(2, 2));
/// ---
LineColumn lineColumn(const(char)[] source, size_t at) {
	assert(at <= source.length, "byte offset lies within source");

	size_t line = 0;
	size_t start = 0;
	foreach (i; 0 .. at) {
		if (fp.string.breaksLine(source, i)) {
			++line;
			start = i + 1;
		}
	}
	immutable pair = LineColumn(LineColumn.init.line + line, at - start + 1);

	assert(byteOffset(pair, source) == at, "computed line/column maps back to its byte offset");
	return pair;
}

/// Finds the 1-based line and byte column of byte offset `at` in the rope `text` in O(log n) time.
///
/// Params:
///   text = Source text stored in a rope.
///   at = Byte offset within `text`, at most `fp.rope.size(text)`.
///
/// Returns: 1-based line and byte column at offset `at`.
///
/// Examples:
/// ---
/// static import fp.rope;
/// auto text = fp.rope.create("abc\ndef").get;
/// scope(exit) fp.rope.free(text);
/// assert(lineColumn(text, 5) == LineColumn(2, 2));
/// ---
LineColumn lineColumn(const fp.rope.Rope text, size_t at) {
	assert(at <= fp.rope.size(text), "byte offset lies within rope");

	immutable line = fp.rope.lineOf(text, at);
	immutable start = fp.rope.lineStart(text, line);

	assert(start != fp.pointer.notFound, "line start exists for rope offset");
	assert(start <= at, "line holding a byte offset starts at or before it");
	return LineColumn(line + 1, at - start + 1);
}


// --- range conversions -------------------------------------------------------

/// Computes a byte-range `Location` for `substring`, which must be a slice of `source`.
///
/// Params:
///   source = Full source text.
///   substring = Slice pointing inside `source`.
///   file = File name attached to the resulting location.
///
/// Returns: Byte-range `Location` spanning `substring` within `source`.
///
/// Examples:
/// ---
/// static immutable source = "one two";
/// const location = fromSubstring(source, source[4 .. 7], "a.c");
/// assert(location == Location(ByteRange("a.c", 4, 7)));
/// ---
Location fromSubstring(const(char)[] source, const(char)[] substring, const(char)[] file = "<unknown>") @trusted {
	assert(substring.ptr >= source.ptr, "substring starts inside source");
	assert(substring.ptr + substring.length <= source.ptr + source.length, "substring ends inside source");

	immutable start = cast(size_t)(substring.ptr - source.ptr);
	return Location(ByteRange(file, start, start + substring.length));
}

/// Resolves `location` into a `LocationKind.lineColumn` `Location` against `source`.
/// A `LocationKind.lineColumn` value is returned unchanged.
///
/// Params:
///   location = Source location to resolve.
///   source = Full source text.
///
/// Returns: Resolved `LocationKind.lineColumn` `Location`.
///
/// Examples:
/// ---
/// assert(resolve(Location(ByteRange("a.c", 4, 6)), "abc\ndef") == Location(LineColumnRange("a.c", LineColumn(2, 1), LineColumn(2, 3))));
/// ---
Location resolve(Location location, const(char)[] source) {
	assert(validateInvariants(location), "location satisfies invariants before resolve");

	if (location.kind == LocationKind.lineColumn) return location;
	const range = LineColumnRange(location.byteRange.file, lineColumn(source, location.byteRange.startByte), lineColumn(source, location.byteRange.endByte));

	assert(range.start.line <= range.end.line, "resolved range does not end on an earlier line than it starts");
	return Location(range);
}

/// Resolves `location` into a `LocationKind.lineColumn` `Location` against the rope `text` in O(log n) time.
/// A `LocationKind.lineColumn` value is returned unchanged.
///
/// Params:
///   location = Source location to resolve.
///   text = Source text stored in a rope.
///
/// Returns: Resolved `LocationKind.lineColumn` `Location`.
///
/// Examples:
/// ---
/// static import fp.rope;
/// auto text = fp.rope.create("abc\ndef").get;
/// scope(exit) fp.rope.free(text);
/// assert(resolve(Location(ByteRange("a.c", 4, 6)), text) == Location(LineColumnRange("a.c", LineColumn(2, 1), LineColumn(2, 3))));
/// ---
Location resolve(Location location, const fp.rope.Rope text) {
	assert(validateInvariants(location), "location satisfies invariants before resolve");

	if (location.kind == LocationKind.lineColumn) return location;
	const range = LineColumnRange(location.byteRange.file, lineColumn(text, location.byteRange.startByte), lineColumn(text, location.byteRange.endByte));

	assert(range.start.line <= range.end.line, "resolved range does not end on an earlier line than it starts");
	return Location(range);
}

/// Converts `location` into a `LocationKind.byteRange` `Location` against `source`.
/// A `LocationKind.byteRange` value is returned unchanged.
///
/// Params:
///   location = Source location within `source`.
///   source = Full source text.
///
/// Returns: Equivalent `LocationKind.byteRange` `Location`.
///
/// Examples:
/// ---
/// assert(byteRange(Location(LineColumnRange("a.c", LineColumn(2, 1), LineColumn(2, 3))), "abc\ndef") == Location(ByteRange("a.c", 4, 6)));
/// ---
Location byteRange(Location location, const(char)[] source) {
	assert(validateInvariants(location), "location satisfies invariants before byteRange");

	if (location.kind == LocationKind.byteRange) return location;
	immutable start = byteOffset(location.lineColumn.start, source);
	immutable end = byteOffset(location.lineColumn.end, source);
	const range = ByteRange(location.lineColumn.file, start, end);

	assert(!startsNoLater(location.lineColumn.start, location.lineColumn.end) || range.startByte <= range.endByte, "a range that does not run backwards keeps its order in bytes");
	return Location(range);
}

/// Converts `location` into a `LocationKind.byteRange` `Location` against the rope `text` in O(log n) time.
/// A `LocationKind.byteRange` value is returned unchanged.
///
/// Params:
///   location = Source location within `text`.
///   text = Source text stored in a rope.
///
/// Returns: Equivalent `LocationKind.byteRange` `Location`.
///
/// Examples:
/// ---
/// static import fp.rope;
/// auto text = fp.rope.create("abc\ndef").get;
/// scope(exit) fp.rope.free(text);
/// assert(byteRange(Location(LineColumnRange("a.c", LineColumn(2, 1), LineColumn(2, 3))), text) == Location(ByteRange("a.c", 4, 6)));
/// ---
Location byteRange(Location location, const fp.rope.Rope text) {
	assert(validateInvariants(location), "location satisfies invariants before byteRange");

	if (location.kind == LocationKind.byteRange) return location;
	immutable start = byteOffset(location.lineColumn.start, text);
	immutable end = byteOffset(location.lineColumn.end, text);
	const range = ByteRange(location.lineColumn.file, start, end);

	assert(!startsNoLater(location.lineColumn.start, location.lineColumn.end) || range.startByte <= range.endByte, "a range that does not run backwards keeps its order in bytes");
	return Location(range);
}


// --- formatting and parsing --------------------------------------------------

/// Formats `location` as `<"file":line:column>` or `<"file":@start-end>`, collapsing equal endpoints.
/// `parseDisplay` reads it back unless the file name holds a `"`.
/// The caller frees the returned string with `fp.string.free`.
///
/// Params:
///   location = Location to format.
///
/// Returns: Formatted `fp.string.String`, or null if an allocation was refused.
///
/// Examples:
/// ---
/// static import fp.string;
/// auto text = display(Location(LineColumnRange("a.c", LineColumn(2, 3), LineColumn(4, 3)))).get;
/// scope(exit) fp.string.free(text);
/// assert(fp.string.equal(text, `<"a.c":2-4:3>`));
/// auto bytes = display(Location(ByteRange("a.c", 4, 9))).get;
/// scope(exit) fp.string.free(bytes);
/// assert(fp.string.equal(bytes, `<"a.c":@4-9>`));
/// ---
std.typecons.Nullable!(fp.string.String) display(Location location) {
	assert(validateInvariants(location), "location satisfies invariants before display");

	fp.string.String out_;
	bool ok;
	if (location.kind == LocationKind.byteRange) {
		ok = fp.string.append(out_, "<\"", location.byteRange.file, "\":@", location.byteRange.startByte);
		if (ok && location.byteRange.startByte != location.byteRange.endByte)
			ok = fp.string.append(out_, "-", location.byteRange.endByte);
		if (ok) ok = fp.string.append(out_, ">");
	} else {
		ok = fp.string.append(out_, "<\"", location.lineColumn.file, "\":", location.lineColumn.start.line);
		if (ok && location.lineColumn.start.line != location.lineColumn.end.line)
			ok = fp.string.append(out_, "-", location.lineColumn.end.line);
		if (ok) ok = fp.string.append(out_, ":", location.lineColumn.start.column);
		if (ok && location.lineColumn.start.column != location.lineColumn.end.column)
			ok = fp.string.append(out_, "-", location.lineColumn.end.column);
		if (ok) ok = fp.string.append(out_, ">");
	}
	if (!ok) {
		fp.string.free(out_);
		return typeof(return).init;
	}

	assert(readsBack(fp.string.slice(out_), location), "parseDisplay reads the formatted location back");
	return typeof(return)(out_);
}

/// Parses a location formatted by `display` (`<"file":line:column>` or `<"file":@start-end>`).
/// The returned `file` field slices `text` directly.
///
/// Params:
///   text = Text to parse in full.
///
/// Returns: Parsed `Location`, or null if `text` is malformed, reversed, or a number overflows.
///
/// Examples:
/// ---
/// auto read = parseDisplay(`<"a.c":2-4:3>`);
/// assert(!read.isNull);
/// assert(read.get == Location(LineColumnRange("a.c", LineColumn(2, 3), LineColumn(4, 3))));
/// assert(parseDisplay(`<"a.c":@4-9>`).get == Location(ByteRange("a.c", 4, 9)));
/// assert(parseDisplay(`<"a.c":2>`).isNull);
/// assert(parseDisplay(`<a.c:2:3>`).isNull);
/// ---
std.typecons.Nullable!Location parseDisplay(const(char)[] text) {
	if (!fp.string.startsWith(text, "<\"")) return typeof(return).init;
	immutable close = fp.string.find(text, "\"", 2);
	if (close == fp.pointer.notFound || !fp.string.startsWith(text, "\":", close)) return typeof(return).init;
	const file = text[2 .. close];
	size_t at = close + 2;
	if (at < text.length && text[at] == '@') {
		++at;
		immutable bytes = readSpan(text, at);
		if (bytes.isNull || at + 1 != text.length || text[at] != '>') return typeof(return).init;
		const out_ = Location(ByteRange(file, bytes.get.first, bytes.get.last));
		if (!validateInvariants(out_)) return typeof(return).init;
		return typeof(return)(out_);
	}
	immutable lines = readSpan(text, at);
	if (lines.isNull) return typeof(return).init;
	if (at >= text.length || text[at++] != ':') return typeof(return).init;
	immutable columns = readSpan(text, at);
	if (columns.isNull) return typeof(return).init;
	if (at + 1 != text.length || text[at] != '>') return typeof(return).init;
	const out_ = Location(LineColumnRange(file, LineColumn(lines.get.first, columns.get.first), LineColumn(lines.get.last, columns.get.last)));
	if (!validateInvariants(out_)) return typeof(return).init;
	return typeof(return)(out_);
}


// --- helpers -----------------------------------------------------------------

// Whether `first` comes before `second` in the text, or is the same place.
private bool startsNoLater(LineColumn first, LineColumn second) {
	if (first.line != second.line) return first.line < second.line;
	return first.column <= second.column;
}

// Whether `parseDisplay` reads `text` back as `location`; it cannot when the file name holds a `"`.
private bool readsBack(const(char)[] text, Location location) {
	if (fp.string.find(fileOf(location), "\"", 0) != fp.pointer.notFound) return true;
	const read = parseDisplay(text);
	if (read.isNull) return false;
	return read.get == location;
}

private struct ParsedNumber {
	size_t value;
	alias value this;
}

// Reads the decimal number at `at`, moving `at` past its digits.
// Null if there is none or it overflows.
private std.typecons.Nullable!ParsedNumber readNumber(const(char)[] text, ref size_t at) {
	immutable start = at;
	while (at < text.length && fp.string.ascii.isDigit(text[at])) ++at;
	immutable parsed = fp.string.numbers.parseUnsigned(text[start .. at]);
	if (parsed.isNull || parsed.get.value > size_t.max) return typeof(return).init;

	assert(at > start, "parsed number consumed at least one digit");
	return typeof(return)(ParsedNumber(cast(size_t) parsed.get.value));
}

private struct Span {
	size_t first;
	size_t last;
}

// Reads `first` or `first-last` at `at`, moving `at` past it.
// Null if either number is missing or overflows, `at` having moved past what was read.
private std.typecons.Nullable!Span readSpan(const(char)[] text, ref size_t at) {
	immutable number = readNumber(text, at);
	if (number.isNull) return typeof(return).init;
	size_t last = number.get;
	if (at < text.length && text[at] == '-') {
		++at;
		immutable second = readNumber(text, at);
		if (second.isNull) return typeof(return).init;
		last = second.get;
	}
	return typeof(return)(Span(number.get, last));
}


// --- tests -------------------------------------------------------------------

version(unittest) static import fp.testing;

@system unittest {
	// Line/column and byte offsets convert both ways in flat text, whatever its line breaks.
	static immutable source = "abc\ndef\ngh";
	assert(byteOffset(LineColumn(1, 1), source) == 0, "first character is at byte 0");
	assert(byteOffset(LineColumn(2, 1), source) == 4, "second line starts after newline");
	assert(byteOffset(LineColumn(3, 2), source) == 9, "third line second byte");
	assert(byteOffset(LineColumn(3, 3), source) == source.length, "one past end is allowed");
	assert(lineColumn(source, 0) == LineColumn(1, 1), "byte 0 maps to 1:1");
	assert(lineColumn(source, 3) == LineColumn(1, 4), "newline itself ends line 1");
	assert(lineColumn(source, source.length) == LineColumn(3, 3), "end offset maps past last character");
	assert(lineColumn("a\rb\rc", 4) == LineColumn(3, 1), "lone CR splits lines");
	assert(byteOffset(LineColumn(3, 1), "a\rb\rc") == 4, "byteOffset honors lone CR");
	assert(lineColumn("a\r\nb\r\nc", 6) == LineColumn(3, 1), "CRLF splits lines");
	assert(byteOffset(LineColumn(3, 1), "a\r\nb\r\nc") == 6, "byteOffset honors CRLF");

	const location = Location(ByteRange("f", 4, 9));
	const detailed = resolve(location, source);
	assert(detailed == Location(LineColumnRange("f", LineColumn(2, 1), LineColumn(3, 2))), "byte range resolves to lines and columns");
	assert(byteRange(detailed, source) == location, "byteRange round-trips resolve");
	assert(byteRange(location, source) == location, "byteRange passes byte-range Location through");
	assert(byteRange(Location(LineColumnRange("f", LineColumn(2, 1), LineColumn(2, 3))), source) == Location(ByteRange("f", 4, 6)), "byteRange converts a range within one line");
	assert(resolve(detailed, source) == detailed, "resolve passes lineColumn Location through");
	assert(location != detailed, "different Location kinds are not equal");
	assert(location.toHash() == byteRange(detailed, source).toHash(), "equal byte-range locations hash identically");
	assert(detailed.toHash() == resolve(location, source).toHash(), "equal lineColumn locations hash identically");
}

@system unittest {
	// A rope answers as the flat text does, at every offset and line.
	static immutable source = "abc\ndef\r\ngh\rij";
	auto rope = fp.rope.create(source).get;
	scope(exit) fp.rope.free(rope);
	foreach (at; 0 .. source.length + 1) {
		immutable pair = lineColumn(source, at);
		assert(lineColumn(rope, at) == pair, "rope lineColumn matches flat slice");
		assert(byteOffset(pair, rope) == byteOffset(pair, source), "rope byteOffset matches flat slice");
	}

	const location = Location(ByteRange("f", 4, 12));
	const detailed = resolve(location, source);
	assert(resolve(location, rope) == detailed, "rope resolve matches slice resolve");
	assert(byteRange(detailed, rope) == location, "rope byteRange round-trips resolve");
	assert(byteRange(location, rope) == location, "rope byteRange passes byte-range Location through");
	assert(resolve(detailed, rope) == detailed, "rope resolve passes lineColumn Location through");
}

@system unittest {
	// Substrings, file names and invariants of both location kinds.
	static immutable words = "one two three";
	const unnamed = fromSubstring(words, words[4 .. 7]);
	assert(unnamed == Location(ByteRange("<unknown>", 4, 7)), "default file name is <unknown>");
	assert(fileOf(fromSubstring(words, words[4 .. 7], "custom.c")) == "custom.c", "explicit file name is preserved");

	const location = Location(ByteRange("f", 4, 9));
	const detailed = Location(LineColumnRange("f", LineColumn(2, 1), LineColumn(3, 2)));
	assert(fileOf(location) == "f", "fileOf reads byteRange filename");
	assert(fileOf(detailed) == "f", "fileOf reads lineColumn filename");
	assert(validateInvariants(location), "valid byteRange passes invariants");
	assert(validateInvariants(detailed), "valid lineColumn passes invariants");
	assert(!validateInvariants(Location(ByteRange("f", 9, 4))), "reversed byteRange fails invariants");
	assert(!validateInvariants(Location(LineColumnRange("f", LineColumn(3, 1), LineColumn(2, 1)))), "reversed lineColumn fails invariants");
}

@system unittest {
	// Whatever display writes, parseDisplay reads back; anything else is refused.
	auto same = display(Location(LineColumnRange("f", LineColumn(2, 3), LineColumn(2, 3)))).get;
	scope(exit) fp.string.free(same);
	assert(fp.string.equal(same, `<"f":2:3>`), "equal start and end collapse");
	assert(parseDisplay(fp.string.slice(same)).get == Location(LineColumnRange("f", LineColumn(2, 3), LineColumn(2, 3))), "single point round-trips");

	auto range = display(Location(LineColumnRange("f", LineColumn(2, 3), LineColumn(4, 5)))).get;
	scope(exit) fp.string.free(range);
	assert(fp.string.equal(range, `<"f":2-4:3-5>`), "distinct start and end format as spans");
	assert(parseDisplay(fp.string.slice(range)).get == Location(LineColumnRange("f", LineColumn(2, 3), LineColumn(4, 5))), "multi-line span round-trips");

	auto sameByte = display(Location(ByteRange("f", 4, 4))).get;
	scope(exit) fp.string.free(sameByte);
	assert(fp.string.equal(sameByte, `<"f":@4>`), "equal byte offsets collapse");
	assert(parseDisplay(fp.string.slice(sameByte)).get == Location(ByteRange("f", 4, 4)), "single byte offset round-trips");

	auto byteSpan = display(Location(ByteRange("f", 4, 9))).get;
	scope(exit) fp.string.free(byteSpan);
	assert(fp.string.equal(byteSpan, `<"f":@4-9>`), "distinct byte offsets format as spans");
	assert(parseDisplay(fp.string.slice(byteSpan)).get == Location(ByteRange("f", 4, 9)), "byte range span round-trips");

	auto quoted = display(Location(LineColumnRange(`a"b`, LineColumn(1, 1), LineColumn(1, 1)))).get;
	scope(exit) fp.string.free(quoted);
	assert(parseDisplay(fp.string.slice(quoted)).isNull, "a file name holding a quote is refused rather than misread");

	assert(fileOf(parseDisplay(`<"a b:c":10:1-2>`).get) == "a b:c", "file name with spaces and colons parses");
	static immutable string[11] malformed = [
		``, `<"f":2:3`, `<"f":2:3> `, `<"f":2:-3>`, `<"f":2-:3>`, `<"f:2:3>`, `<"f":99999999999999999999:1>`,
		`<"f":4-2:1>`, `<"f":@>`, `<"f":@9-4>`, `<"f":@4-9`
	];
	foreach (bad; malformed)
		assert(parseDisplay(bad).isNull, "malformed display text is rejected");
}

@system unittest {
	// Each allocation in turn is refused, until there are enough for the whole string.
	for (size_t budget = 0;; ++budget) {
		immutable previous = fp.testing.limitAllocations(budget);
		auto text = display(Location(LineColumnRange("f", LineColumn(2, 3), LineColumn(4, 5))));
		fp.testing.restoreAllocator(previous);
		if (text.isNull) continue;
		assert(fp.string.equal(text.get, `<"f":2-4:3-5>`), "display succeeds once allocations suffice");
		fp.string.free(text.get);
		break;
	}
	for (size_t budget = 0;; ++budget) {
		immutable previous = fp.testing.limitAllocations(budget);
		auto text = display(Location(ByteRange("f", 4, 9)));
		fp.testing.restoreAllocator(previous);
		if (text.isNull) continue;
		assert(fp.string.equal(text.get, `<"f":@4-9>`), "byteRange display succeeds once allocations suffice");
		fp.string.free(text.get);
		break;
	}
}
