#!/usr/bin/env python3
"""Builds the unittests and the example for wasm32-wasi and runs them in a browser, or headlessly under Node, through @bjorn3/browser_wasi_shim's WASI and @emnapi/wasi-threads.

It asks `dub describe` for each configuration's sources and import paths, compiling libfp in alongside.
The build links against a wasi-sdk sysroot and compiler-rt builtins, downloaded once into bin/wasi-sdk unless WASI_SYSROOT and WASI_BUILTINS name local copies.
It links with `wasm-ld` from PATH (or WASM_LD), falling back to LDC's internal linker.

Usage:
  tools/wasi.py            build bin/wasi/diagnose-tests.wasm, bin/wasi/diagnose-example.wasm and the page that runs them
  tools/wasi.py --serve    ... then serve bin/wasi on http://localhost:8000 to open in a browser
  tools/wasi.py --node     ... then run the same page script under Node, exiting with the tests' status
"""
import argparse, functools, glob, http.server, os, shutil, subprocess, sys, tarfile, urllib.request

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
out = os.path.join(root, 'bin', 'wasi')
sdk = os.path.join(root, 'bin', 'wasi-sdk')
page = os.path.join(root, 'tests', 'wasi')
compiler = os.environ.get('DC', 'ldc2')
tests = os.path.join(out, 'diagnose-tests.wasm')
example = os.path.join(out, 'diagnose-example.wasm')

sdk_version = '34'
release = f'https://github.com/WebAssembly/wasi-sdk/releases/download/wasi-sdk-{sdk_version}/'
target = 'wasm32-wasip1'
packages = ['@bjorn3/browser_wasi_shim@0.4.2', '@emnapi/wasi-threads@2.2.0']


def fetch(name):
	"""Downloads and unpacks a wasi-sdk release archive into bin/wasi-sdk, unless already there, and returns where it unpacked."""
	destination = os.path.join(sdk, name)
	if not os.path.isdir(destination):
		os.makedirs(sdk, exist_ok=True)
		archive = destination + '.tar.gz'
		print(f'downloading {name}', file=sys.stderr)
		urllib.request.urlretrieve(release + name + '.tar.gz', archive)
		with tarfile.open(archive) as tar:
			tar.extractall(sdk, filter='data')
		os.remove(archive)
	return destination


def describe(config, *flags):
	"""Runs `dub describe` for configuration `config` with `flags` and returns its non-empty output lines; exits with dub's output if it fails."""
	result = subprocess.run(['dub', 'describe', *flags, '-c', config, '--compiler=' + compiler],
		cwd=root, capture_output=True, text=True)
	if result.returncode != 0:
		sys.exit(result.stdout + result.stderr)
	return [line.strip() for line in result.stdout.splitlines() if line.strip()]


def link(config, wasm, flags):
	"""Compiles dub configuration `config` with the extra compiler `flags` and links it into `wasm`."""
	sysroot = os.environ.get('WASI_SYSROOT') or fetch(f'wasi-sysroot-{sdk_version}.0')
	builtins = os.environ.get('WASI_BUILTINS') or os.path.join(
		fetch(f'libclang_rt-{sdk_version}.0'), 'wasm32-unknown-wasip1', 'libclang_rt.builtins.a')
	libs = os.path.join(sysroot, 'lib', target)

	import_paths = describe(config, '--import-paths')
	sources = describe(config, '--data=source-files', '--data-list')
	# dub lists only libdiagnose's own modules; libfp must be compiled in too, or it would not link.
	for path in import_paths:
		try:
			outside = os.path.commonpath([root, os.path.abspath(path)]) != root
		except ValueError:
			outside = True
		if outside:
			sources += sorted(glob.glob(os.path.join(path, '**', '*.d'), recursive=True))
	compile = [compiler, '-mtriple=wasm32-unknown-wasi', '-betterC', '-checkaction=C', *flags,
		*('-I' + path for path in import_paths), '-od=' + out, *sources]
	# The long-double archive replaces libc's printf, so it must come first; D's `real` is a 128-bit long double here.
	link_arguments = [os.path.join(libs, 'crt1-command.o'), '-L' + libs, '-lc-printscan-long-double', '-lc', builtins]

	linker = os.environ.get('WASM_LD') or shutil.which('wasm-ld')
	if linker:
		object_file = os.path.splitext(wasm)[0] + '.o'
		subprocess.run([*compile, '-c', '-of=' + object_file], cwd=root, check=True)
		subprocess.run([linker, '-o', wasm, *link_arguments, object_file], cwd=root, check=True)
	else:
		subprocess.run([*compile, '--link-internally', '-of=' + wasm, *('-L' + argument for argument in link_arguments)], cwd=root, check=True)


def install():
	"""Installs the WASI packages beside the page scripts, which import them by relative path in the browser and Node alike."""
	if not all(os.path.isdir(os.path.join(out, 'node_modules', *package.rpartition('@')[0].split('/'))) for package in packages):
		subprocess.run(['npm', 'install', '--no-save', '--no-package-lock', '--prefix', out, *packages],
			check=True, shell=os.name == 'nt')


def build():
	"""Builds the wasm test and example binaries into bin/wasi and copies the page scripts beside it."""
	os.makedirs(out, exist_ok=True)
	# Debug, like `dub test`.
	link('unittest', tests, ['-unittest', '-d-debug'])
	link('example', example, [])

	for name in os.listdir(page):
		shutil.copy(os.path.join(page, name), out)
	install()


class IsolatedHandler(http.server.SimpleHTTPRequestHandler):
	"""Serves with the headers that make a page cross-origin isolated, without which a browser offers no shared memory."""
	def end_headers(self):
		"""Adds the cross-origin isolation headers, then ends the header block."""
		self.send_header('Cross-Origin-Opener-Policy', 'same-origin')
		self.send_header('Cross-Origin-Embedder-Policy', 'require-corp')
		super().end_headers()


def serve(port):
	"""Serves bin/wasi on `port` until interrupted."""
	handler = functools.partial(IsolatedHandler, directory=out)
	with http.server.ThreadingHTTPServer(('localhost', port), handler) as server:
		print(f'open http://localhost:{port}/ to run the tests (Ctrl+C stops the server)', file=sys.stderr)
		try:
			server.serve_forever()
		except KeyboardInterrupt:
			pass


def run_node():
	"""Runs the page script under Node and returns the tests' exit status."""
	return subprocess.run(['node', os.path.join(out, 'node.mjs'), tests, example]).returncode


def main():
	"""Parses the command line, builds, then serves or runs the tests as asked."""
	parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
	mode = parser.add_mutually_exclusive_group()
	mode.add_argument('--serve', nargs='?', const=8000, type=int, metavar='PORT', help='serve the test page for a browser')
	mode.add_argument('--node', action='store_true', help='run the tests and the example under Node')
	options = parser.parse_args()

	build()
	if options.serve:
		serve(options.serve)
	elif options.node:
		sys.exit(run_node())


if __name__ == '__main__':
	main()
