static import diagnose;
import diagnose.diagnostics : addSource, free, hasErrors, push;
import diagnose.render : printAll;
static import fp.dynarray;
static import fp.io;
static import fp.string;
static import std.typecons;


// Moves `made` into `field`; false, leaving `field` alone, if the allocation behind it was refused.
private bool take(ref fp.string.String field, std.typecons.Nullable!(fp.string.String) made) {
	if (made.isNull) return false;
	field = made.get;
	return true;
}

private bool addMissingReturn(ref diagnose.Manager manager) {
	static immutable complexExample =
`my_function : (x : i32, y : i32) -> i32 = {
	%1 : i32 = add(x, y)
	%2 : i32 = multiply(%1, x)
	%3 : i32 = subtract(%2, y)
	// Missing return statement!
}

caller : () = {
	%10 : i32 = 5
	%11 : i32 = 10
	%12 : i32 = my_function(%10, %11)
	_ : _ = return()
}`;
	if (!manager.addSource("complex.doir", complexExample)) return false;

	diagnose.Diagnostic missingReturn;
	bool handedOver = false;
	scope(exit) if (!handedOver) missingReturn.free();
	missingReturn.kind = diagnose.Kind.error;
	missingReturn.code = "E601";
	if (!take(missingReturn.message, fp.string.clone("Function body must end with a terminator"))) return false;
	missingReturn.location = diagnose.Location(diagnose.LineColumnRange("complex.doir", diagnose.LineColumn(1, 43), diagnose.LineColumn(6, 0)));

	diagnose.Diagnostic.Annotation terminator;
	terminator.range = diagnose.Location(diagnose.LineColumnRange("", diagnose.LineColumn(6, 1), diagnose.LineColumn(6, 2)));
	if (!take(terminator.message, fp.string.joined("Expected ", diagnose.Ansi.blue, "return", diagnose.Ansi.reset, " or ", diagnose.Ansi.blue, "halt", diagnose.Ansi.reset, " here"))) return false;
	if (!fp.dynarray.pushBack(missingReturn.annotations, terminator)) return false;

	diagnose.Diagnostic.Annotation returnType;
	returnType.range = diagnose.Location(diagnose.LineColumnRange("", diagnose.LineColumn(1, 37), diagnose.LineColumn(1, 40)));
	if (!take(returnType.message, fp.string.joined("Function declared to return ", diagnose.Ansi.magenta, "i32", diagnose.Ansi.reset))) return false;
	returnType.color = diagnose.Ansi.cyan;
	if (!fp.dynarray.pushBack(missingReturn.annotations, returnType)) return false;

	if (!take(missingReturn.contextMessage, fp.string.joined("This function block requires a ", diagnose.Ansi.blue, "return", diagnose.Ansi.reset, " statement"))) return false;
	if (!take(missingReturn.note, fp.string.joined(
		"Add ", diagnose.Ansi.blue, "_ : _ = return(%3)", diagnose.Ansi.reset, " to return the computed value"
	))) return false;
	handedOver = true;
	return manager.push(missingReturn) !is null;
}

private bool addNamespaceError(ref diagnose.Manager manager) {
	static immutable namespaceExample =
`math : namespace = {
    vec2 : type = { x : f32 y : f32 }
}

physics : namespace = {
    vec2 : type = { x : f64 y : f64 z : f64 }
}

%1 : f32 = 1.0
%2 : f32 = 2.0
%3 : vec2 = vec2(%1, %2)
`;
	if (!manager.addSource("namespaces.doir", namespaceExample)) return false;

	diagnose.Diagnostic ambiguousType;
	bool handedOver = false;
	scope(exit) if (!handedOver) ambiguousType.free();
	ambiguousType.kind = diagnose.Kind.error;
	ambiguousType.code = "E602";
	if (!take(ambiguousType.message, fp.string.clone("Ambiguous type reference"))) return false;
	ambiguousType.location = diagnose.Location(diagnose.LineColumnRange("namespaces.doir", diagnose.LineColumn(11, 6), diagnose.LineColumn(11, 10)));

	diagnose.Diagnostic.Annotation mathDefinition;
	mathDefinition.range = diagnose.Location(diagnose.LineColumnRange("", diagnose.LineColumn(2, 5), diagnose.LineColumn(2, 9)));
	if (!take(mathDefinition.message, fp.string.joined("Could refer to ", diagnose.Ansi.brightMagenta, diagnose.Ansi.bold, "math.vec2", diagnose.Ansi.reset, " defined here"))) return false;
	mathDefinition.color = diagnose.Ansi.cyan;
	if (!fp.dynarray.pushBack(ambiguousType.annotations, mathDefinition)) return false;

	diagnose.Diagnostic.Annotation physicsDefinition;
	physicsDefinition.range = diagnose.Location(diagnose.LineColumnRange("", diagnose.LineColumn(6, 5), diagnose.LineColumn(6, 9)));
	if (!take(physicsDefinition.message, fp.string.joined(
		"Could refer to ", diagnose.Ansi.brightMagenta, diagnose.Ansi.bold, "physics.vec2", diagnose.Ansi.reset, " defined here"
	))) return false;
	physicsDefinition.color = diagnose.Ansi.cyan;
	if (!fp.dynarray.pushBack(ambiguousType.annotations, physicsDefinition)) return false;

	if (!take(ambiguousType.contextMessage, fp.string.joined("Multiple definitions of ", diagnose.Ansi.brightBlue, "vec2", diagnose.Ansi.reset, " are visible in this scope"))) return false;
	if (!take(ambiguousType.note, fp.string.joined(
		"Use a fully qualified name like ", diagnose.Ansi.brightBlue, "math.vec2", diagnose.Ansi.reset,
		" or ", diagnose.Ansi.brightBlue, "physics.vec2", diagnose.Ansi.reset
	))) return false;
	handedOver = true;
	return manager.push(ambiguousType) !is null;
}

private bool addComptimeError(ref diagnose.Manager manager) {
	static immutable comptimeExample =
`comp_pow : (mantissa : type.comptime(i32), base : i32) -> i32 = {
	%1 : i32 = multiply(base, mantissa)
	%2 : i32 = multiply(%1, %1)
	_ : _ = return(%2)
}

runtime_value : i32 = 5
result : i32 = comp_pow(runtime_value, 2)
`;
	if (!manager.addSource("comptime.doir", comptimeExample)) return false;

	diagnose.Diagnostic comptimeViolation;
	bool handedOver = false;
	scope(exit) if (!handedOver) comptimeViolation.free();
	comptimeViolation.kind = diagnose.Kind.error;
	comptimeViolation.code = "E603";
	if (!take(comptimeViolation.message, fp.string.clone("Comptime parameter requires compile-time constant"))) return false;
	comptimeViolation.location = diagnose.Location(diagnose.LineColumnRange("comptime.doir", diagnose.LineColumn(8, 25), diagnose.LineColumn(8, 38)));

	diagnose.Diagnostic.Annotation runtimeValue;
	runtimeValue.range = diagnose.Location(diagnose.LineColumnRange("", diagnose.LineColumn(8, 25), diagnose.LineColumn(8, 38)));
	if (!take(runtimeValue.message, fp.string.joined("This value is computed at ", diagnose.Ansi.brightMagenta, diagnose.Ansi.bold, "runtime", diagnose.Ansi.reset))) return false;
	if (!fp.dynarray.pushBack(comptimeViolation.annotations, runtimeValue)) return false;

	diagnose.Diagnostic.Annotation comptimeParameter;
	comptimeParameter.range = diagnose.Location(diagnose.LineColumnRange("", diagnose.LineColumn(1, 13), diagnose.LineColumn(1, 42)));
	if (!take(comptimeParameter.message, fp.string.joined("Parameter requires ", diagnose.Ansi.brightMagenta, diagnose.Ansi.bold, "compile-time", diagnose.Ansi.reset, " value"))) return false;
	comptimeParameter.color = diagnose.Ansi.cyan;
	if (!fp.dynarray.pushBack(comptimeViolation.annotations, comptimeParameter)) return false;

	if (!take(comptimeViolation.contextMessage, fp.string.joined(
		"The ", diagnose.Ansi.brightBlue, "mantissa", diagnose.Ansi.reset, " parameter is marked as ", diagnose.Ansi.brightBlue, "comptime", diagnose.Ansi.reset
	))) return false;
	if (!take(comptimeViolation.note, fp.string.clone("Only compile-time constants can be passed to comptime parameters"))) return false;
	handedOver = true;
	return manager.push(comptimeViolation) !is null;
}

private bool addOptimizationNote(ref diagnose.Manager manager) {
	static immutable optimizationExample =
`%1 : i32 = 100
%2 : i32 = 0

loop_body : block = {
	%3 : i32 = add(%2, %1)
	_ : _ = yield(%3)
}

%4 : i1 = is_less(%2, %1)
result : type.pointer(i32) = while(%4, loop_body)
`;
	if (!manager.addSource("optimization.doir", optimizationExample)) return false;

	diagnose.Diagnostic constantLoop;
	bool handedOver = false;
	scope(exit) if (!handedOver) constantLoop.free();
	constantLoop.kind = diagnose.Kind.note;
	if (!take(constantLoop.message, fp.string.clone("Loop condition uses constant values"))) return false;
	constantLoop.location = diagnose.Location(diagnose.LineColumnRange("optimization.doir", diagnose.LineColumn(9, 11), diagnose.LineColumn(9, 26)));

	diagnose.Diagnostic.Annotation constantZero;
	constantZero.range = diagnose.Location(diagnose.LineColumnRange("", diagnose.LineColumn(9, 19), diagnose.LineColumn(9, 21)));
	if (!take(constantZero.message, fp.string.joined("This is constant: ", diagnose.Ansi.brightMagenta, diagnose.Ansi.bold, "0", diagnose.Ansi.reset))) return false;
	constantZero.color = diagnose.Ansi.blue;
	if (!fp.dynarray.pushBack(constantLoop.annotations, constantZero)) return false;

	diagnose.Diagnostic.Annotation constantHundred;
	constantHundred.range = diagnose.Location(diagnose.LineColumnRange("", diagnose.LineColumn(9, 23), diagnose.LineColumn(9, 25)));
	if (!take(constantHundred.message, fp.string.joined("This is constant: ", diagnose.Ansi.brightMagenta, diagnose.Ansi.bold, "100", diagnose.Ansi.reset))) return false;
	constantHundred.color = diagnose.Ansi.blue;
	if (!fp.dynarray.pushBack(constantLoop.annotations, constantHundred)) return false;

	diagnose.Diagnostic.Annotation predicateFunction;
	predicateFunction.range = diagnose.Location(diagnose.LineColumnRange("", diagnose.LineColumn(9, 11), diagnose.LineColumn(9, 18)));
	if (!take(predicateFunction.message, fp.string.joined("This is function: ", diagnose.Ansi.blue, diagnose.Ansi.bold, "is_less", diagnose.Ansi.reset))) return false;
	predicateFunction.color = diagnose.Ansi.blue;
	if (!fp.dynarray.pushBack(constantLoop.annotations, predicateFunction)) return false;

	if (!take(constantLoop.note, fp.string.clone("Consider computing this at compile-time or using variables that change"))) return false;
	handedOver = true;
	return manager.push(constantLoop) !is null;
}

private bool addCrossFileError(ref diagnose.Manager manager) {
	static immutable shapesExample =
`circle : type = { radius : f32 }

area : (shape : circle) -> f32 = {
	%1 : f32 = multiply(shape.radius, shape.radius)
	%2 : f32 = multiply(%1, 3.14159)
	_ : _ = return(%2)
}
`;
	static immutable mainExample =
`import : _ = shapes

square : type = { side : f32 }

my_square : square = { side = 2.0 }
result : f32 = shapes.area(my_square)
`;
	if (!manager.addSource("shapes.doir", shapesExample)) return false;
	if (!manager.addSource("main.doir", mainExample)) return false;

	diagnose.Diagnostic argumentType;
	bool handedOver = false;
	scope(exit) if (!handedOver) argumentType.free();
	argumentType.kind = diagnose.Kind.error;
	argumentType.code = "E604";
	if (!take(argumentType.message, fp.string.clone("Argument type does not match parameter type"))) return false;
	argumentType.location = diagnose.Location(diagnose.LineColumnRange("main.doir", diagnose.LineColumn(6, 28), diagnose.LineColumn(6, 37)));

	diagnose.Diagnostic.Annotation argument;
	argument.range = diagnose.Location(diagnose.LineColumnRange("", diagnose.LineColumn(6, 28), diagnose.LineColumn(6, 37)));
	if (!take(argument.message, fp.string.joined("Argument has type ", diagnose.Ansi.brightMagenta, diagnose.Ansi.bold, "square", diagnose.Ansi.reset))) return false;
	if (!fp.dynarray.pushBack(argumentType.annotations, argument)) return false;

	diagnose.Diagnostic.Annotation parameter;
	parameter.range = diagnose.Location(diagnose.LineColumnRange("shapes.doir", diagnose.LineColumn(3, 17), diagnose.LineColumn(3, 23)));
	if (!take(parameter.message, fp.string.joined(
		"Parameter ", diagnose.Ansi.brightBlue, "shape", diagnose.Ansi.reset, " declared to require ",
		diagnose.Ansi.brightMagenta, diagnose.Ansi.bold, "circle", diagnose.Ansi.reset, " here"
	))) return false;
	parameter.color = diagnose.Ansi.cyan;
	if (!fp.dynarray.pushBack(argumentType.annotations, parameter)) return false;

	if (!take(argumentType.contextMessage, fp.string.joined("Call to ", diagnose.Ansi.brightBlue, "shapes.area", diagnose.Ansi.reset, " defined in another file"))) return false;
	if (!take(argumentType.note, fp.string.joined("Pass a value of type ", diagnose.Ansi.blue, "circle", diagnose.Ansi.reset, " instead"))) return false;
	handedOver = true;
	return manager.push(argumentType) !is null;
}

private bool addUnicodeError(ref diagnose.Manager manager) {
	// ByteRange locations, resolved against the registered source, keep columns right through multi-byte text.
	static immutable unicodeExample =
		"café : (naïve : i32) -> i32 = {\n" ~
		"\t%1 : i32 = add(naïve, 1)\n" ~
		"\t_ : _ = return(%1)\n" ~
		"}\n" ~
		"\n" ~
		"result : i32 = café(\"\U0001F600\")\n";
	if (!manager.addSource("unicode.doir", unicodeExample)) return false;

	immutable emojiAt = fp.string.find(unicodeExample, "\"\U0001F600\"");
	immutable parameterTypeAt = fp.string.find(unicodeExample, "i32");
	const emojiSpan = diagnose.Location(diagnose.ByteRange("unicode.doir", emojiAt, emojiAt + "\"\U0001F600\"".length));
	const parameterTypeSpan = diagnose.Location(diagnose.ByteRange("", parameterTypeAt, parameterTypeAt + "i32".length));

	diagnose.Diagnostic unicodeArgument;
	bool handedOver = false;
	scope(exit) if (!handedOver) unicodeArgument.free();
	unicodeArgument.kind = diagnose.Kind.error;
	unicodeArgument.code = "E605";
	if (!take(unicodeArgument.message, fp.string.clone("String literal cannot be converted to i32"))) return false;
	unicodeArgument.location = emojiSpan;

	diagnose.Diagnostic.Annotation emojiArgument;
	emojiArgument.range = emojiSpan;
	if (!take(emojiArgument.message, fp.string.joined(
		"Expected a numeric ", diagnose.Ansi.blue, "i32", diagnose.Ansi.reset, " value here, found ",
		diagnose.Ansi.brightMagenta, diagnose.Ansi.bold, "\"\U0001F600\"", diagnose.Ansi.reset
	))) return false;
	if (!fp.dynarray.pushBack(unicodeArgument.annotations, emojiArgument)) return false;

	diagnose.Diagnostic.Annotation unicodeParameter;
	unicodeParameter.range = parameterTypeSpan;
	if (!take(unicodeParameter.message, fp.string.joined(
		"Parameter ", diagnose.Ansi.brightBlue, "naïve", diagnose.Ansi.reset, " declared as ", diagnose.Ansi.brightMagenta, diagnose.Ansi.bold, "i32", diagnose.Ansi.reset, " here"
	))) return false;
	unicodeParameter.color = diagnose.Ansi.cyan;
	if (!fp.dynarray.pushBack(unicodeArgument.annotations, unicodeParameter)) return false;

	if (!take(unicodeArgument.contextMessage, fp.string.joined("Call to ", diagnose.Ansi.brightBlue, "café", diagnose.Ansi.reset, " with a non-numeric argument"))) return false;
	if (!take(unicodeArgument.note, fp.string.clone(
		"Emoji and other Unicode text can't be implicitly converted to i32 — pass a numeric literal instead"
	))) return false;
	handedOver = true;
	return manager.push(unicodeArgument) !is null;
}

extern(C) int main() {
	cast(void) fp.io.enableAnsiColorsAndUTF8();
	diagnose.Manager manager;
	scope(exit) manager.free();

	if (!addMissingReturn(manager)) return 2;
	if (!addNamespaceError(manager)) return 2;
	if (!addComptimeError(manager)) return 2;
	if (!addOptimizationNote(manager)) return 2;
	if (!addCrossFileError(manager)) return 2;
	if (!addUnicodeError(manager)) return 2;

	if (fp.io.print("\n=== Complex DOIR Diagnostics ===\n\n").isNull) return 2;
	if (!manager.printAll()) return 2;
	return manager.hasErrors() ? 1 : 0;
}
