# libdiagnose

Ariadne-style compiler diagnostics for `-betterC` D: multi-span source annotations, colors, notes, and UTF-8-aware line rendering built on [libfp](https://github.com/doir-lang/libfp).

## Mental model and constraints

- **Register sources, then push diagnostics:** A `Manager` holds named source buffers and a list of `Diagnostic` values.
  Each `Diagnostic` owns its message strings and `Annotation` array, and is released when the `Manager` is freed.
- **Line/column or byte-offset spans:** Locations use `Location` from `diagnose.source_location`, holding either a 1-based `LineColumnRange` or a `ByteRange` resolved lazily against registered sources.
- **Plain data and free functions:** No GC or druntime; clean up with `diagnose.free(manager)`, and free a `Diagnostic` yourself only until `push` takes it.
- **LDC only:** Depends on `libfp`, which rejects DMD at compile time under `-betterC`.

## Quick start

```d
static import diagnose;
static import fp.dynarray;
static import fp.io;
static import fp.string;

import diagnose.diagnostics : addSource, free, push;
import diagnose.render : printAll;

extern(C) int main() {
	cast(void) fp.io.enableAnsiColorsAndUTF8();
	diagnose.Manager manager;
	scope(exit) manager.free();

	if (!manager.addSource("main.doir", "x : i32 = \"oops\"\n")) return 1;

	diagnose.Diagnostic diagnostic;
	bool handedOver = false;
	scope(exit) if (!handedOver) diagnostic.free();
	diagnostic.kind = diagnose.Kind.error;
	diagnostic.code = "E001";
	diagnostic.location = diagnose.Location(diagnose.LineColumnRange("main.doir", diagnose.LineColumn(1, 11), diagnose.LineColumn(1, 17)));
	auto message = fp.string.clone("Type mismatch");
	if (message.isNull) return 1;
	diagnostic.message = message.get;

	diagnose.Diagnostic.Annotation annotation;
	annotation.range = diagnose.Location(diagnose.LineColumnRange("", diagnose.LineColumn(1, 11), diagnose.LineColumn(1, 17)));
	auto label = fp.string.clone("expected i32, found string");
	if (label.isNull) return 1;
	annotation.message = label.get;
	if (!fp.dynarray.pushBack(diagnostic.annotations, annotation)) return 1;

	// `push` owns the diagnostic from here, freeing it itself if it refuses.
	handedOver = true;
	if (manager.push(diagnostic) is null) return 1;
	if (!manager.printAll()) return 1;
	return 0;
}
```

See [examples/example.d](examples/example.d) for a full multi-line, multi-annotation showcase.

## File map

Files are listed in recommended reading order: source location types first, then the diagnostic model, then the renderer, and finally the umbrella re-export.

### Library (`source/diagnose/`)

| Path | Module | Role |
| --- | --- | --- |
| [source/diagnose/source_location.d](source/diagnose/source_location.d) | `diagnose.source_location` | `LineColumn`, `ByteRange`, `LineColumnRange`, and offset/line-column conversions. |
| [source/diagnose/diagnostics.d](source/diagnose/diagnostics.d) | `diagnose.diagnostics` | `Ansi` palette, `Kind`, `Diagnostic`, `Annotation`, `Fix`, `SourceFile`, and `Manager`. |
| [source/diagnose/render.d](source/diagnose/render.d) | `diagnose.render` | `RenderConfig`, `ColorMode`, `CharSet`, and Ariadne-style source rendering (`render`, `printAll`). |
| [source/diagnose/package.d](source/diagnose/package.d) | `diagnose` | Public re-export of source locations, diagnostics, and rendering. |

### Examples, tests, and tools

| Path | Role |
| --- | --- |
| [examples/example.d](examples/example.d) | Standalone demo rendering multi-span diagnostics with colors and notes. |
| [tests/runner.d](tests/runner.d) | `-betterC` unittest runner (add new modules with unittests here). |
| [tools/lint.py](tools/lint.py) | Enforces the rules in [AGENTS.md](AGENTS.md). |
| [tools/doctest.py](tools/doctest.py) | Compiles and runs every DDoc example and reports missing docs. |
| [tools/coverage.py](tools/coverage.py) | Per-module line coverage under plain D. |
| [tools/wasi.py](tools/wasi.py) | Builds and runs tests and the example on `wasm32-wasi`. |
| [tests/wasi/](tests/wasi/) | Browser and Node WASI harness (runs tests, then renders the example). |

## Building and testing

Requires [dub](https://dub.pm) and LDC.

```sh
dub build --config=library --compiler=ldc2   # static library
dub test --compiler=ldc2                     # build and run unittests
dub run --config=example --compiler=ldc2     # render the example diagnostics
python3 tools/doctest.py                     # compile and run all DDoc examples
python3 tools/lint.py                        # check AGENTS.md rules
python3 tools/coverage.py                    # per-module coverage (-v for uncovered lines)
```

Do not use `dub test -c <other-config>` under `-betterC`; build and run non-default test configurations directly.

## WebAssembly

```sh
python3 tools/wasi.py --node     # run unittests and example under Node
python3 tools/wasi.py --serve    # run unittests and render colored example in a browser
```

[tools/wasi.py](tools/wasi.py) downloads `wasi-sdk` into `bin/wasi-sdk` on first use (override with `WASI_SYSROOT` and `WASI_BUILTINS`).

## Contributing

Read [AGENTS.md](AGENTS.md) for code style, layering, and testing rules.
