/// Core diagnostic data model: `Ansi` palette, `Diagnostic`, `SourceFile`, and `Manager` for collecting diagnostics against registered source buffers.
module diagnose.diagnostics;

static import diagnose.source_location;
static import fp.dynarray;
static import fp.lifecycle;
static import fp.pointer;
static import fp.string;
static import std.typecons;

@nogc nothrow:


// --- public types ------------------------------------------------------------

/// ANSI escape sequences for text styles, foreground colors, and background colors.
///
/// Examples:
/// ---
/// assert(Ansi.red[0] == '\033');
/// assert(Ansi.reset == "\033[0m");
/// ---
struct Ansi {
	enum string reset = "\033[0m"; /// Reset all text attributes.
	enum string bold = "\033[1m"; /// Bold or increased intensity.
	enum string dim = "\033[2m"; /// Dim or decreased intensity.
	enum string underline = "\033[4m"; /// Underlined text.

	enum string black = "\033[30m"; /// Black foreground.
	enum string red = "\033[31m"; /// Red foreground.
	enum string green = "\033[32m"; /// Green foreground.
	enum string yellow = "\033[33m"; /// Yellow foreground.
	enum string blue = "\033[34m"; /// Blue foreground.
	enum string magenta = "\033[35m"; /// Magenta foreground.
	enum string cyan = "\033[36m"; /// Cyan foreground.
	enum string white = "\033[37m"; /// White foreground.

	enum string brightBlack = "\033[90m"; /// Bright black (gray) foreground.
	enum string brightRed = "\033[91m"; /// Bright red foreground.
	enum string brightGreen = "\033[92m"; /// Bright green foreground.
	enum string brightYellow = "\033[93m"; /// Bright yellow foreground.
	enum string brightBlue = "\033[94m"; /// Bright blue foreground.
	enum string brightMagenta = "\033[95m"; /// Bright magenta foreground.
	enum string brightCyan = "\033[96m"; /// Bright cyan foreground.
	enum string brightWhite = "\033[97m"; /// Bright white foreground.

	enum string backgroundBlack = "\033[40m"; /// Black background.
	enum string backgroundRed = "\033[41m"; /// Red background.
	enum string backgroundGreen = "\033[42m"; /// Green background.
	enum string backgroundYellow = "\033[43m"; /// Yellow background.
	enum string backgroundBlue = "\033[44m"; /// Blue background.
	enum string backgroundMagenta = "\033[45m"; /// Magenta background.
	enum string backgroundCyan = "\033[46m"; /// Cyan background.
	enum string backgroundWhite = "\033[47m"; /// White background.

	enum string backgroundBrightBlack = "\033[100m"; /// Bright black (gray) background.
	enum string backgroundBrightRed = "\033[101m"; /// Bright red background.
	enum string backgroundBrightGreen = "\033[102m"; /// Bright green background.
	enum string backgroundBrightYellow = "\033[103m"; /// Bright yellow background.
	enum string backgroundBrightBlue = "\033[104m"; /// Bright blue background.
	enum string backgroundBrightMagenta = "\033[105m"; /// Bright magenta background.
	enum string backgroundBrightCyan = "\033[106m"; /// Bright cyan background.
	enum string backgroundBrightWhite = "\033[107m"; /// Bright white background.
}

/// Severity level of a diagnostic.
///
/// Examples:
/// ---
/// assert(Kind.info < Kind.error);
/// ---
enum Kind {
	info, /// Information that requires no action.
	note, /// A remark worth knowing.
	warning, /// A likely problem that does not stop compilation.
	error, /// A problem; `hasErrors` reports whether any were pushed.
}

/// A diagnostic message about a source range, with span annotations, an optional code, context message, closing note, and quick fixes.
/// Owns its `fp.string.String` fields, `annotations`, and `fixes`; release them with `free`.
///
/// Examples:
/// ---
/// static import fp.string;
/// Diagnostic diagnostic;
/// scope(exit) free(diagnostic);
/// diagnostic.kind = Kind.error;
/// diagnostic.code = "E001";
/// diagnostic.message = fp.string.clone("type mismatch").get;
/// assert(validateInvariants(diagnostic));
/// ---
struct Diagnostic {
	/// A labeled source span drawn under its line with an underline and connector.
	struct Annotation {
		diagnose.source_location.Location range; /// The span it points at (`LineColumnRange` or `ByteRange`); an empty file means the diagnostic's own file, a column of 0 means end of line, and an equal or zero end marks a single column.
		const(char)[] color = Ansi.magenta; /// The ANSI color its underline and connector are drawn in.
		fp.string.String message; /// The owned text shown beside the connector.
	}

	/// A structured source edit that resolves the diagnostic for an editor quick fix: `replacement` written over `range`.
	/// An empty range inserts text, and an empty replacement deletes it.
	/// `render` does not draw fixes; repeat actionable guidance in an annotation or note.
	struct Fix {
		diagnose.source_location.Location range; /// What it replaces (`LineColumnRange` or `ByteRange`); an empty file means the diagnostic's own file.
		fp.string.String title; /// The owned menu title for the edit, such as "Insert `)`".
		fp.string.String replacement; /// The owned replacement text, or empty to delete `range`.
		bool preferred = false; /// Whether an editor may apply it automatically as the primary fix.
	}

	diagnose.source_location.Location location; /// The primary range it highlights (`LineColumnRange` or `ByteRange`); an empty file renders without source.
	const(char)[] code; /// Optional short identifier shown before the severity as `[<code>]`, such as `"E601"` or `"WF-Term"`.
	fp.string.String message; /// The owned headline text.
	fp.string.String contextMessage; /// Optional owned summary drawn below the source block, or empty.
	fp.string.String note; /// Optional owned closing note, or empty.
	fp.dynarray.DynamicArray!Annotation annotations; /// Owned span annotations attached to this diagnostic.
	fp.dynarray.DynamicArray!Fix fixes; /// Owned quick-fix edits offered in order.
	Kind kind; /// How severe this diagnostic is.
}

/// A registered source file: borrowed views of its name and text alongside an owned index of line start offsets.
///
/// Examples:
/// ---
/// Manager manager;
/// scope(exit) free(manager);
/// assert(addSource(manager, "a.c", "int x;\n"));
/// assert(manager.sourceFiles[0].filename == "a.c");
/// ---
struct SourceFile {
	const(char)[] filename; /// The name diagnostics refer to it by.
	const(char)[] source; /// Its full UTF-8 text.
	fp.dynarray.DynamicArray!size_t lineStarts; /// Byte offset where each 1-based line begins; a trailing newline starts an empty last line.
}

/// Collects diagnostics and the source files they reference so they can be inspected or rendered.
/// Release it with `free`.
///
/// Examples:
/// ---
/// Manager manager;
/// scope(exit) free(manager);
/// assert(validateInvariants(manager));
/// ---
struct Manager {
	fp.dynarray.DynamicArray!Diagnostic diagnostics; /// Owned diagnostics in push order.
	fp.dynarray.DynamicArray!SourceFile sourceFiles; /// Registered source files; names and text are borrowed while line indices are owned.
}


// --- lifecycle ---------------------------------------------------------------

/// Frees all owned strings, annotations, and fixes in `diagnostic`, leaving it empty.
///
/// Params:
///   diagnostic = Diagnostic to release.
///
/// Examples:
/// ---
/// static import diagnose.source_location;
/// static import fp.dynarray;
/// static import fp.string;
/// Diagnostic diagnostic;
/// diagnostic.message = fp.string.clone("unused variable").get;
/// assert(fp.dynarray.pushBack(diagnostic.fixes, Diagnostic.Fix(diagnose.source_location.Location.init, fp.string.clone("Remove it").get)));
/// free(diagnostic);
/// assert(fp.string.size(diagnostic.message) == 0);
/// assert(fp.dynarray.size(diagnostic.fixes) == 0);
/// ---
void free(ref Diagnostic diagnostic) @trusted {
	fp.string.free(diagnostic.message);
	fp.string.free(diagnostic.contextMessage);
	fp.string.free(diagnostic.note);
	fp.dynarray.free(diagnostic.annotations);
	fp.dynarray.free(diagnostic.fixes);

	assert(diagnostic.message == fp.string.String.init, "diagnostic message is cleared");
	assert(fp.dynarray.size(diagnostic.annotations) == 0, "diagnostic annotations are cleared");
	assert(fp.dynarray.size(diagnostic.fixes) == 0, "diagnostic fixes are cleared");
}

/// Frees all diagnostics and source registrations owned by `manager`, leaving it empty.
///
/// Params:
///   manager = Manager to release.
///
/// Examples:
/// ---
/// Manager manager;
/// assert(push(manager, Diagnostic.init) !is null);
/// free(manager);
/// assert(fp.dynarray.size(manager.diagnostics) == 0);
/// ---
void free(ref Manager manager) @trusted {
	assert(validateInvariants(manager), "manager invariants violated before free");

	clear(manager);
	fp.dynarray.free(manager.diagnostics);
	fp.dynarray.free(manager.sourceFiles);

	assert(fp.dynarray.size(manager.diagnostics) == 0, "manager diagnostics buffer is released");
	assert(fp.dynarray.size(manager.sourceFiles) == 0, "manager source files buffer is released");
}


// --- building diagnostics and managing sources -------------------------------

/// Appends `annotation` to `diagnostic`, setting its range to the start of `diagnostic.location` in the same representation (`LineColumnRange` or `ByteRange`).
///
/// Params:
///   diagnostic = Target diagnostic.
///   annotation = Annotation to append; its file name is kept and its start/end are set to the start of `diagnostic.location`.
///
/// Returns: True on success, or false if allocation was refused (leaving `diagnostic` unchanged and freeing `annotation`).
///
/// Examples:
/// ---
/// static import diagnose.source_location;
/// static import fp.string;
/// Diagnostic diagnostic;
/// scope(exit) free(diagnostic);
/// diagnostic.location = diagnose.source_location.Location(diagnose.source_location.LineColumnRange("a.c", diagnose.source_location.LineColumn(2, 5), diagnose.source_location.LineColumn(2, 9)));
/// assert(pushAnnotationAtStart(diagnostic, Diagnostic.Annotation(diagnose.source_location.Location.init, Ansi.magenta, fp.string.clone("here").get)));
/// assert(diagnostic.annotations[0].range.lineColumn.start == diagnose.source_location.LineColumn(2, 5));
/// assert(diagnostic.annotations[0].range.lineColumn.end == diagnose.source_location.LineColumn(2, 5));
/// ---
bool pushAnnotationAtStart(ref Diagnostic diagnostic, Diagnostic.Annotation annotation) {
	assert(validateInvariants(diagnostic), "diagnostic invariants violated before pushAnnotationAtStart");

	immutable before = fp.dynarray.size(diagnostic.annotations);
	const file = diagnose.source_location.fileOf(annotation.range);
	if (diagnostic.location.kind == diagnose.source_location.LocationKind.byteRange) {
		immutable startByte = diagnostic.location.byteRange.startByte;
		annotation.range = diagnose.source_location.Location(diagnose.source_location.ByteRange(file, startByte, startByte));
	} else {
		immutable start = diagnostic.location.lineColumn.start;
		annotation.range = diagnose.source_location.Location(diagnose.source_location.LineColumnRange(file, start, start));
	}
	immutable pushed = fp.dynarray.pushBack(diagnostic.annotations, annotation);

	assert(fp.dynarray.size(diagnostic.annotations) == before + pushed, "annotation count increased by one when pushed");
	assert(validateInvariants(diagnostic), "diagnostic invariants violated after pushAnnotationAtStart");
	return pushed;
}

/// Appends `annotation` to `diagnostic`, setting its range to the end of `diagnostic.location` in the same representation (`LineColumnRange` or `ByteRange`).
///
/// Params:
///   diagnostic = Target diagnostic.
///   annotation = Annotation to append; its file name is kept and its start/end are set to the end of `diagnostic.location`.
///
/// Returns: True on success, or false if allocation was refused (leaving `diagnostic` unchanged and freeing `annotation`).
///
/// Examples:
/// ---
/// static import diagnose.source_location;
/// static import fp.string;
/// Diagnostic diagnostic;
/// scope(exit) free(diagnostic);
/// diagnostic.location = diagnose.source_location.Location(diagnose.source_location.LineColumnRange("a.c", diagnose.source_location.LineColumn(2, 5), diagnose.source_location.LineColumn(2, 9)));
/// assert(pushAnnotationAtEnd(diagnostic, Diagnostic.Annotation(diagnose.source_location.Location.init, Ansi.magenta, fp.string.clone("there").get)));
/// assert(diagnostic.annotations[0].range.lineColumn.start == diagnose.source_location.LineColumn(2, 9));
/// assert(diagnostic.annotations[0].range.lineColumn.end == diagnose.source_location.LineColumn(2, 9));
/// ---
bool pushAnnotationAtEnd(ref Diagnostic diagnostic, Diagnostic.Annotation annotation) {
	assert(validateInvariants(diagnostic), "diagnostic invariants violated before pushAnnotationAtEnd");

	immutable before = fp.dynarray.size(diagnostic.annotations);
	const file = diagnose.source_location.fileOf(annotation.range);
	if (diagnostic.location.kind == diagnose.source_location.LocationKind.byteRange) {
		immutable endByte = diagnostic.location.byteRange.endByte;
		annotation.range = diagnose.source_location.Location(diagnose.source_location.ByteRange(file, endByte, endByte));
	} else {
		immutable end = diagnostic.location.lineColumn.end;
		annotation.range = diagnose.source_location.Location(diagnose.source_location.LineColumnRange(file, end, end));
	}
	immutable pushed = fp.dynarray.pushBack(diagnostic.annotations, annotation);

	assert(fp.dynarray.size(diagnostic.annotations) == before + pushed, "annotation count increased by one when pushed");
	assert(validateInvariants(diagnostic), "diagnostic invariants violated after pushAnnotationAtEnd");
	return pushed;
}

/// Registers `source` as the text of `filename`, replacing any previous registration under the same name.
/// Both slices are borrowed, not copied, so call `removeSource` or `clear` before freeing either buffer.
///
/// Params:
///   manager = Target manager.
///   filename = File name used by diagnostics.
///   source = Full UTF-8 text of the file.
///
/// Returns: True on success, or false if allocation was refused (leaving existing registrations unchanged).
///
/// Examples:
/// ---
/// static import fp.dynarray;
/// Manager manager;
/// scope(exit) free(manager);
/// assert(addSource(manager, "a.c", "int x;\n"));
/// assert(addSource(manager, "a.c", "int y;\n"));
/// assert(fp.dynarray.size(manager.sourceFiles) == 1);
/// ---
bool addSource(ref Manager manager, const(char)[] filename, const(char)[] source) @trusted {
	assert(validateInvariants(manager), "manager invariants violated before addSource");

	auto starts = indexLines(source);
	if (fp.dynarray.size(starts) == 0) return false;
	immutable i = indexOfFile(manager.sourceFiles, filename);
	if (i == fp.pointer.notFound) {
		immutable pushed = fp.dynarray.pushBack(manager.sourceFiles, SourceFile(filename, source, starts));
		assert(validateInvariants(manager), "manager invariants violated after addSource");
		return pushed;
	}
	manager.sourceFiles[i].source = source;
	fp.lifecycle.moveInto(manager.sourceFiles[i].lineStarts, starts);

	assert(fp.dynarray.size(starts) == 0, "moved line index was emptied");
	assert(indexOfFile(manager.sourceFiles, filename) == i, "replaced file kept its unique registration slot");
	assert(validateInvariants(manager), "manager invariants violated after addSource replaced a source");
	return true;
}

/// Ends the registration of `filename`, if present.
/// Diagnostics already pushed against `filename` still render with a notice that the source is unavailable.
///
/// Params:
///   manager = Target manager.
///   filename = File name to remove.
///
/// Returns: True if `filename` was registered and removed, or false if it was not found.
///
/// Examples:
/// ---
/// Manager manager;
/// scope(exit) free(manager);
/// assert(addSource(manager, "a.c", "int x;\n"));
/// assert(removeSource(manager, "a.c"));
/// assert(!removeSource(manager, "a.c"));
/// ---
bool removeSource(ref Manager manager, const(char)[] filename) @trusted {
	assert(validateInvariants(manager), "manager invariants violated before removeSource");

	immutable i = indexOfFile(manager.sourceFiles, filename);
	if (i == fp.pointer.notFound) return false;
	cast(void) fp.dynarray.removeAt(manager.sourceFiles, i);

	assert(indexOfFile(manager.sourceFiles, filename) == fp.pointer.notFound, "removed file is no longer registered");
	assert(validateInvariants(manager), "manager invariants violated after removeSource");
	return true;
}

/// Appends `diagnostic` to `manager`, transferring ownership of everything `diagnostic` owns.
/// The returned pointer stays valid until the next `push`, `clear`, or `free`.
///
/// Params:
///   manager = Target manager.
///   diagnostic = Diagnostic to store.
///
/// Returns: Pointer to the stored copy, or null if allocation was refused (leaving `manager` unchanged and freeing `diagnostic`).
///
/// Examples:
/// ---
/// static import fp.string;
/// Manager manager;
/// scope(exit) free(manager);
/// Diagnostic diagnostic;
/// diagnostic.message = fp.string.clone("unused variable").get;
/// const stored = push(manager, diagnostic);
/// assert(stored !is null);
/// assert(fp.string.equal(stored.message, "unused variable"));
/// ---
Diagnostic* push(ref Manager manager, Diagnostic diagnostic) @trusted {
	assert(validateInvariants(manager), "manager invariants violated before push");
	assert(validateInvariants(diagnostic), "pushed diagnostic satisfies invariants");

	if (!fp.dynarray.pushBack(manager.diagnostics, diagnostic)) return null;
	Diagnostic* stored = &manager.diagnostics[fp.dynarray.size(manager.diagnostics) - 1];

	assert(validateInvariants(manager), "manager invariants violated after push");
	return stored;
}

/// Frees every diagnostic in `manager` and ends every source registration, keeping `manager` reusable.
/// Source registrations end too because `manager` cannot verify that borrowed source buffers outlive the cleared batch.
///
/// Params:
///   manager = Manager to clear.
///
/// Examples:
/// ---
/// static import fp.dynarray;
/// Manager manager;
/// scope(exit) free(manager);
/// assert(addSource(manager, "a.c", "int x;\n"));
/// assert(push(manager, Diagnostic.init) !is null);
/// clear(manager);
/// assert(fp.dynarray.size(manager.diagnostics) == 0);
/// assert(!removeSource(manager, "a.c"));
/// ---
void clear(ref Manager manager) @trusted {
	assert(validateInvariants(manager), "manager invariants violated before clear");

	fp.dynarray.clear(manager.diagnostics);
	fp.dynarray.clear(manager.sourceFiles);

	assert(fp.dynarray.size(manager.diagnostics) == 0, "all diagnostics were cleared");
	assert(fp.dynarray.size(manager.sourceFiles) == 0, "all source registrations were cleared");
	assert(!hasErrors(manager), "no errors remain after clear");
	assert(validateInvariants(manager), "manager invariants violated after clear");
}


// --- queries and invariants --------------------------------------------------

/// Reports whether any diagnostic pushed to `manager` has `Kind.error`.
///
/// Params:
///   manager = Manager to inspect.
///
/// Returns: True if at least one pushed diagnostic is an error.
///
/// Examples:
/// ---
/// Manager manager;
/// scope(exit) free(manager);
/// Diagnostic diagnostic;
/// diagnostic.kind = Kind.error;
/// assert(push(manager, diagnostic) !is null);
/// assert(hasErrors(manager));
/// ---
bool hasErrors(ref const Manager manager) @trusted {
	assert(validateInvariants(manager), "manager invariants violated before hasErrors");

	foreach (i; 0 .. fp.dynarray.size(manager.diagnostics))
		if (manager.diagnostics[i].kind == Kind.error) return true;
	return false;
}

/// Resolves `location` to a `LineColumnRange` using `manager`'s registered line indices in O(log lines) time.
/// A `LocationKind.lineColumn` value is returned directly; a `LocationKind.byteRange` requires its file to be registered in `manager`.
///
/// Params:
///   manager = Manager holding registered source files.
///   location = Location to resolve.
///
/// Returns: Resolved `LineColumnRange`, or null if `location` is a `ByteRange` whose file is not registered.
///
/// Examples:
/// ---
/// static import diagnose.source_location;
/// Manager manager;
/// scope(exit) free(manager);
/// assert(addSource(manager, "a.c", "abc\ndef"));
/// auto resolved = resolve(manager, diagnose.source_location.Location(diagnose.source_location.ByteRange("a.c", 4, 6)));
/// assert(!resolved.isNull);
/// assert(resolved.get == diagnose.source_location.LineColumnRange("a.c", diagnose.source_location.LineColumn(2, 1), diagnose.source_location.LineColumn(2, 3)));
/// assert(resolve(manager, diagnose.source_location.Location(diagnose.source_location.ByteRange("missing.c", 0, 1))).isNull);
/// ---
std.typecons.Nullable!(diagnose.source_location.LineColumnRange) resolve(ref const Manager manager, diagnose.source_location.Location location) @trusted {
	assert(validateInvariants(manager), "manager invariants violated before resolve");
	assert(diagnose.source_location.validateInvariants(location), "location satisfies invariants before resolve");

	if (location.kind == diagnose.source_location.LocationKind.lineColumn) return typeof(return)(location.lineColumn);
	const file = fileNamed(manager.sourceFiles, location.byteRange.file);
	if (file is null) return typeof(return).init;
	return typeof(return)(resolveInFile(*file, location));
}

/// Checks that `diagnostic` has a valid `Kind` and that its location, annotations, and fixes all satisfy `Location` invariants.
///
/// Params:
///   diagnostic = Diagnostic to validate.
///
/// Returns: True if all invariants hold.
///
/// Examples:
/// ---
/// static import diagnose.source_location;
/// Diagnostic diagnostic;
/// assert(validateInvariants(diagnostic));
/// diagnostic.location = diagnose.source_location.Location(diagnose.source_location.LineColumnRange("a.c", diagnose.source_location.LineColumn(3, 1), diagnose.source_location.LineColumn(1, 1)));
/// assert(!validateInvariants(diagnostic));
/// ---
bool validateInvariants(ref const Diagnostic diagnostic) @trusted {
	if (diagnostic.kind > Kind.max) return false;
	if (!diagnose.source_location.validateInvariants(diagnostic.location)) return false;
	foreach (i; 0 .. fp.dynarray.size(diagnostic.annotations))
		if (!diagnose.source_location.validateInvariants(diagnostic.annotations[i].range)) return false;
	foreach (i; 0 .. fp.dynarray.size(diagnostic.fixes))
		if (!diagnose.source_location.validateInvariants(diagnostic.fixes[i].range)) return false;
	return true;
}

/// Checks that `manager` has unique registered filenames, strictly increasing line indices within each source buffer, and valid diagnostics.
///
/// Params:
///   manager = Manager to validate.
///
/// Returns: True if all invariants hold.
///
/// Examples:
/// ---
/// Manager manager;
/// scope(exit) free(manager);
/// assert(validateInvariants(manager));
/// assert(addSource(manager, "a.c", "int x;\n"));
/// assert(validateInvariants(manager));
/// ---
bool validateInvariants(ref const Manager manager) @trusted {
	immutable files = fp.dynarray.size(manager.sourceFiles);
	foreach (i; 0 .. files) {
		const file = &manager.sourceFiles[i];
		foreach (other; i + 1 .. files)
			if (manager.sourceFiles[other].filename == file.filename) return false;
		immutable lineCount = fp.dynarray.size(file.lineStarts);
		if (lineCount == 0) return false;
		if (file.lineStarts[0] != 0) return false;
		foreach (line; 1 .. lineCount) {
			if (file.lineStarts[line] <= file.lineStarts[line - 1]) return false;
			if (file.lineStarts[line] > file.source.length) return false;
		}
	}
	foreach (i; 0 .. fp.dynarray.size(manager.diagnostics))
		if (!validateInvariants(manager.diagnostics[i])) return false;
	return true;
}


// --- package helpers ---------------------------------------------------------

/// Looks up a registered source file by exact `filename`, or returns null if not found.
package(diagnose) const(SourceFile)* fileNamed(ref const fp.dynarray.DynamicArray!SourceFile files, const(char)[] filename) @trusted {
	immutable i = indexOfFile(files, filename);
	return i == fp.pointer.notFound ? null : &files[i];
}

/// Reports whether `file` contains 1-based line `number`.
package(diagnose) bool hasLine(ref const SourceFile file, size_t number) {
	assert(fp.dynarray.size(file.lineStarts) > 0, "source file has a non-empty line index");

	return number != 0 && number <= fp.dynarray.size(file.lineStarts);
}

/// Returns the text of 1-based line `number` in `file` without its trailing line break.
package(diagnose) const(char)[] lineText(ref const SourceFile file, size_t number) @trusted {
	assert(hasLine(file, number), "requested line exists in source file");

	immutable start = file.lineStarts[number - 1];

	assert(start <= file.source.length, "indexed line starts within source buffer");
	return file.source[start .. fp.string.lineEnd(file.source, start)];
}

/// Resolves `location` against `file`'s line index in O(log lines) time, clamping out-of-range byte offsets to `file.source.length`.
package(diagnose) diagnose.source_location.LineColumnRange resolveInFile(ref const SourceFile file, diagnose.source_location.Location location) @trusted {
	if (location.kind == diagnose.source_location.LocationKind.lineColumn) return location.lineColumn;
	immutable start = lineColumnInFile(file, location.byteRange.startByte);
	immutable end = lineColumnInFile(file, location.byteRange.endByte);
	return diagnose.source_location.LineColumnRange(location.byteRange.file, start, end);
}


// --- helpers -----------------------------------------------------------------

private diagnose.source_location.LineColumn lineColumnInFile(ref const SourceFile file, size_t byteOffset) @trusted {
	immutable lineCount = fp.dynarray.size(file.lineStarts);
	assert(lineCount > 0, "source file has a non-empty line index");

	immutable clamped = byteOffset <= file.source.length ? byteOffset : file.source.length;
	size_t line = 0;
	size_t pastLine = lineCount;
	while (line + 1 < pastLine) {
		immutable middle = line + (pastLine - line) / 2;
		if (file.lineStarts[middle] <= clamped) line = middle;
		else pastLine = middle;
	}

	assert(file.lineStarts[line] <= clamped, "resolved line starts at or before offset");
	assert(line + 1 == lineCount || clamped < file.lineStarts[line + 1], "resolved line ends after offset");
	return diagnose.source_location.LineColumn(line + 1, clamped - file.lineStarts[line] + 1);
}

private size_t indexOfFile(ref const fp.dynarray.DynamicArray!SourceFile files, const(char)[] filename) @trusted {
	assert(fp.dynarray.size(files) < fp.pointer.allocationRefused, "file count stays below sentinel range");

	foreach (i; 0 .. fp.dynarray.size(files))
		if (files[i].filename == filename) return i;
	return fp.pointer.notFound;
}

// Empty if an allocation was refused.
private fp.dynarray.DynamicArray!size_t indexLines(const(char)[] source) @trusted {
	fp.dynarray.DynamicArray!size_t starts;
	if (!fp.dynarray.pushBack(starts, size_t(0))) return starts;
	for (size_t at = 0; at < source.length; ++at) {
		if (fp.string.breaksLine(source, at)) {
			if (!fp.dynarray.pushBack(starts, at + 1)) {
				fp.dynarray.free(starts);
				return starts;
			}
		}
	}

	assert(fp.dynarray.size(starts) == fp.string.lineBreakCount(source) + 1, "line count equals line breaks plus one");
	foreach (i; 1 .. fp.dynarray.size(starts)) {
		assert(starts[i - 1] < starts[i], "line starts are strictly increasing");
		assert(starts[i] <= source.length, "line start lies within source");
	}
	return starts;
}


// --- tests -------------------------------------------------------------------

version(unittest) {
	static import fp.testing;

	private Diagnostic makeDiagnostic(Kind kind, const(char)[] message, diagnose.source_location.Location location) {
		Diagnostic diagnostic;
		diagnostic.kind = kind;
		diagnostic.message = fp.string.clone(message).get;
		assert(fp.string.size(diagnostic.message) == message.length, "test message allocation succeeds");
		diagnostic.location = location;
		return diagnostic;
	}

	private Diagnostic.Annotation makeAnnotation(diagnose.source_location.Location range, const(char)[] message, const(char)[] color = Ansi.magenta) {
		fp.string.String text = fp.string.clone(message).get;
		assert(fp.string.size(text) == message.length, "test annotation allocation succeeds");
		return Diagnostic.Annotation(range, color, text);
	}
}

@system unittest {
	// LineColumnRange diagnostics anchor annotations at their start and end, and keep explicit spans.
	Diagnostic diagnostic = makeDiagnostic(Kind.error, "boom", diagnose.source_location.Location(diagnose.source_location.LineColumnRange("a.c", diagnose.source_location.LineColumn(3, 2), diagnose.source_location.LineColumn(3, 9))));
	scope(exit) free(diagnostic);
	assert(diagnostic.pushAnnotationAtStart(makeAnnotation(diagnose.source_location.Location.init, "here", Ansi.green)), "start annotation pushes");
	assert(diagnostic.pushAnnotationAtEnd(makeAnnotation(diagnose.source_location.Location.init, "there", Ansi.red)), "end annotation pushes");
	assert(fp.dynarray.pushBack(diagnostic.annotations, makeAnnotation(diagnose.source_location.Location(diagnose.source_location.LineColumnRange("b.c", diagnose.source_location.LineColumn(1, 1), diagnose.source_location.LineColumn(1, 5))), "elsewhere", Ansi.blue)), "span annotation pushes");
	assert(fp.dynarray.size(diagnostic.annotations) == 3, "diagnostic holds three annotations");
	assert(diagnostic.annotations[0].range.lineColumn.start == diagnose.source_location.LineColumn(3, 2), "first annotation sits at start");
	assert(diagnostic.annotations[1].range.lineColumn.start == diagnose.source_location.LineColumn(3, 9), "second annotation sits at end");
	assert(diagnostic.annotations[2].range.lineColumn.file == "b.c", "third annotation preserves foreign file");
	assert(diagnostic.annotations[2].range.lineColumn.end == diagnose.source_location.LineColumn(1, 5), "third annotation preserves span end");
}

@system unittest {
	// ByteRange diagnostics work identically with pushAnnotationAtStart and pushAnnotationAtEnd.
	Diagnostic byByte = makeDiagnostic(Kind.warning, "bytes", diagnose.source_location.Location(diagnose.source_location.ByteRange("a.c", 10, 20)));
	scope(exit) free(byByte);
	assert(byByte.pushAnnotationAtStart(makeAnnotation(diagnose.source_location.Location.init, "start")), "byte start annotation pushes");
	assert(byByte.pushAnnotationAtEnd(makeAnnotation(diagnose.source_location.Location.init, "end")), "byte end annotation pushes");
	assert(byByte.annotations[0].range.kind == diagnose.source_location.LocationKind.byteRange, "start annotation keeps byteRange kind");
	assert(byByte.annotations[0].range.byteRange.startByte == 10, "byte start annotation sits at startByte");
	assert(byByte.annotations[1].range.byteRange.endByte == 20, "byte end annotation sits at endByte");
}

@system unittest {
	// Fixes are owned like annotations, so `free` releases them; one deleting text has an empty replacement.
	Diagnostic diagnostic = makeDiagnostic(Kind.error, "boom", diagnose.source_location.Location(diagnose.source_location.LineColumnRange("a.c", diagnose.source_location.LineColumn(3, 2), diagnose.source_location.LineColumn(3, 9))));
	scope(exit) free(diagnostic);
	assert(fp.dynarray.pushBack(diagnostic.fixes, Diagnostic.Fix(diagnose.source_location.Location(diagnose.source_location.LineColumnRange("", diagnose.source_location.LineColumn(3, 9), diagnose.source_location.LineColumn(3, 9))), fp.string.clone("Insert `;`").get, fp.string.clone(";").get, true)), "insert fix pushes");
	assert(fp.dynarray.pushBack(diagnostic.fixes, Diagnostic.Fix(diagnose.source_location.Location(diagnose.source_location.ByteRange("", 2, 9)), fp.string.clone("Remove it").get)), "delete fix pushes");
	assert(fp.dynarray.size(diagnostic.fixes) == 2, "diagnostic holds two fixes");
	assert(diagnostic.fixes[0].preferred, "first fix is preferred");
	assert(fp.string.size(diagnostic.fixes[1].replacement) == 0, "delete fix has empty replacement");
}

@system unittest {
	// A refused allocation leaves the diagnostic unchanged and frees the passed annotation.
	Diagnostic empty;
	Diagnostic.Annotation refused = makeAnnotation(diagnose.source_location.Location(diagnose.source_location.LineColumnRange("", diagnose.source_location.LineColumn(1, 1), diagnose.source_location.LineColumn(1, 1))), "refused");
	immutable previous = fp.testing.limitAllocations(0);
	immutable pushed = empty.pushAnnotationAtStart(refused);
	fp.testing.restoreAllocator(previous);
	assert(!pushed, "pushAnnotationAtStart refuses under zero allocation budget");
	assert(fp.dynarray.size(empty.annotations) == 0, "refused push leaves annotations empty");
}

@system unittest {
	// Registering a name twice replaces its source, and push, hasErrors and clear track what was pushed.
	Manager manager;
	scope(exit) free(manager);
	assert(addSource(manager, "a.c", "one\n"), "first source registers");
	assert(addSource(manager, "a.c", "one\ntwo\n"), "re-registering replaces existing source");
	assert(addSource(manager, "b.c", "three\n"), "second source registers");
	assert(fp.dynarray.size(manager.sourceFiles) == 2, "manager holds two unique sources");
	assert(validateInvariants(manager), "registrations left the manager invalid");

	assert(fp.dynarray.size(manager.diagnostics) == 0, "new manager starts empty");
	assert(!hasErrors(manager), "empty manager has no errors");
	assert(push(manager, makeDiagnostic(Kind.note, "fyi", diagnose.source_location.Location(diagnose.source_location.LineColumnRange("a.c", diagnose.source_location.LineColumn(1, 1), diagnose.source_location.LineColumn(1, 4))))) !is null, "note pushes");
	assert(fp.dynarray.size(manager.diagnostics) == 1, "one diagnostic stored");
	assert(!hasErrors(manager), "note does not count as error");
	const stored = push(manager, makeDiagnostic(Kind.error, "bad", diagnose.source_location.Location(diagnose.source_location.ByteRange("a.c", 0, 3))));
	assert(stored is &manager.diagnostics[1], "push returns pointer to stored diagnostic");
	assert(fp.dynarray.size(manager.diagnostics) == 2, "two diagnostics stored");
	assert(hasErrors(manager), "error diagnostic triggers hasErrors");

	clear(manager);
	assert(fp.dynarray.size(manager.diagnostics) == 0, "clear removes diagnostics");
	assert(!hasErrors(manager), "clear resets hasErrors");
	assert(!removeSource(manager, "a.c"), "clear drops first source");
	assert(!removeSource(manager, "b.c"), "clear drops second source");
}

@system unittest {
	// Binary search resolution on SourceFile.lineStarts matches flat lineColumn at every byte offset.
	Manager manager;
	scope(exit) free(manager);
	static immutable text = "one\ntwo\r\n\rthree";
	assert(addSource(manager, "a.c", text), "source registers");
	foreach (at; 0 .. text.length + 1) {
		const resolved = resolve(manager, diagnose.source_location.Location(diagnose.source_location.ByteRange("a.c", at, at)));
		assert(!resolved.isNull, "registered byte range resolves");
		assert(resolved.get.start == diagnose.source_location.lineColumn(text, at), "lineStarts binary search matches flat lineColumn");
	}
	assert(resolve(manager, diagnose.source_location.Location(diagnose.source_location.LineColumnRange("missing.c", diagnose.source_location.LineColumn(1, 1), diagnose.source_location.LineColumn(1, 2)))).get.start == diagnose.source_location.LineColumn(1, 1), "lineColumn location resolves without source");
	assert(resolve(manager, diagnose.source_location.Location(diagnose.source_location.ByteRange("missing.c", 0, 1))).isNull, "unregistered byte range resolves to null");
}

@system unittest {
	// Refused allocations leave the manager unchanged and free the passed diagnostic.
	Manager empty;
	scope(exit) free(empty);
	Diagnostic refused = makeDiagnostic(Kind.error, "refused", diagnose.source_location.Location.init);
	immutable previous = fp.testing.limitAllocations(0);
	immutable added = addSource(empty, "c.c", "four\n");
	const stored = push(empty, refused);
	fp.testing.restoreAllocator(previous);
	assert(!added, "addSource fails under zero budget");
	assert(stored is null, "push fails under zero budget");
	assert(fp.dynarray.size(empty.sourceFiles) == 0, "failed addSource leaves sourceFiles empty");
	assert(fp.dynarray.size(empty.diagnostics) == 0, "failed push leaves diagnostics empty");
}

@system unittest {
	// However far indexing the lines got before a refusal, nothing is registered.
	Manager manager;
	scope(exit) free(manager);
	static immutable string manyLines = "a\nb\nc\nd\ne\nf\ng\nh\ni\nj\nk\nl\nm\nn\no\np\nq\nr\ns\nt\n";
	for (size_t budget = 0;; ++budget) {
		immutable previous = fp.testing.limitAllocations(budget);
		immutable added = addSource(manager, "d.c", manyLines);
		fp.testing.restoreAllocator(previous);
		if (added) break;
		assert(fp.dynarray.size(manager.sourceFiles) == 0, "partial line indexing leaves no registration");
	}
	assert(removeSource(manager, "d.c"), "registered source can be removed");
}

@system unittest {
	// Heap filenames freed while the manager is still live verify that removing or clearing drops all borrows.
	Manager manager;
	scope(exit) free(manager);
	enum firstName = "a.c";
	enum secondName = "b.c";
	char* firstBuffer = fp.pointer.allocate!char(firstName.length);
	char* secondBuffer = fp.pointer.allocate!char(secondName.length);
	assert(firstBuffer !is null, "first filename buffer allocates");
	assert(secondBuffer !is null, "second filename buffer allocates");
	fp.lifecycle.copy(firstBuffer[0 .. firstName.length], firstName);
	fp.lifecycle.copy(secondBuffer[0 .. secondName.length], secondName);

	assert(addSource(manager, firstBuffer[0 .. firstName.length], "alpha\n"), "first heap-named source registers");
	assert(addSource(manager, secondBuffer[0 .. secondName.length], "beta\n"), "second heap-named source registers");
	assert(fileNamed(manager.sourceFiles, "a.c").source == "alpha\n", "lookup finds first source");
	assert(lineText(*fileNamed(manager.sourceFiles, "a.c"), 1) == "alpha", "first line text matches");
	assert(lineText(*fileNamed(manager.sourceFiles, "a.c"), 2) == "", "trailing newline produces empty second line");
	assert(!hasLine(*fileNamed(manager.sourceFiles, "a.c"), 3), "line past end is absent");

	assert(removeSource(manager, firstBuffer[0 .. firstName.length]), "removing first source succeeds");
	fp.pointer.free(firstBuffer);
	assert(!removeSource(manager, "a.c"), "removed source cannot be removed twice");
	assert(!removeSource(manager, "never-registered.c"), "unknown source returns false");
	assert(fileNamed(manager.sourceFiles, "a.c") is null, "removed source is no longer found");
	assert(fileNamed(manager.sourceFiles, "b.c").source == "beta\n", "surviving source remains intact");

	assert(addSource(manager, "c.c", "gamma\n"), "adding another source does not touch freed name");
	clear(manager);
	fp.pointer.free(secondBuffer);
	assert(!removeSource(manager, "b.c"), "cleared source is gone");
	assert(fileNamed(manager.sourceFiles, "b.c") is null, "cleared source lookup returns null");
	assert(addSource(manager, "d.c", "delta\n"), "manager stays usable after clear");
	assert(addSource(manager, "d.c", "x\ny\nz"), "re-registration replaces line index");
	assert(lineText(*fileNamed(manager.sourceFiles, "d.c"), 3) == "z", "third line of replaced source matches");
	assert(!hasLine(*fileNamed(manager.sourceFiles, "d.c"), 4), "line 4 is absent after replacement");
}

@system unittest {
	// The validators catch reversed ranges and malformed line indices.
	Diagnostic badRange;
	scope(exit) free(badRange);
	assert(fp.dynarray.pushBack(badRange.annotations, makeAnnotation(diagnose.source_location.Location(diagnose.source_location.ByteRange("a.c", 5, 2)), "bad")), "bad annotation pushes");
	assert(!validateInvariants(badRange), "reversed annotation range fails validation");
	fp.dynarray.clear(badRange.annotations);
	assert(fp.dynarray.pushBack(badRange.fixes, Diagnostic.Fix(diagnose.source_location.Location(diagnose.source_location.ByteRange("a.c", 5, 2)), fp.string.clone("bad").get)), "bad fix pushes");
	assert(!validateInvariants(badRange), "reversed fix range fails validation");

	Manager corrupt;
	assert(fp.dynarray.pushBack(corrupt.sourceFiles, SourceFile("dup.c", "x")), "empty lineStarts entry pushes");
	assert(!validateInvariants(corrupt), "empty lineStarts fails validation");
	assert(fp.dynarray.pushBack(corrupt.sourceFiles[0].lineStarts, size_t(1)), "nonzero first start pushes");
	assert(!validateInvariants(corrupt), "nonzero first lineStart fails validation");
	corrupt.sourceFiles[0].lineStarts[0] = 0;
	assert(fp.dynarray.pushBack(corrupt.sourceFiles[0].lineStarts, size_t(0)), "non-increasing start pushes");
	assert(!validateInvariants(corrupt), "non-increasing lineStarts fails validation");
	corrupt.sourceFiles[0].lineStarts[1] = 5;
	assert(!validateInvariants(corrupt), "lineStart past source length fails validation");
	fp.dynarray.free(corrupt.sourceFiles);
}
