#!/usr/bin/env bash
# Copyright (c) 2026 Alexander Medvednikov.
# Use of this source code is governed by the GNU General Public License
# version 3, which can be found in the LICENSE file.

# Checks that every native method declared by the Java sources is exported by
# the APK's native libraries for each ABI. A missing JNI export throws
# UnsatisfiedLinkError at the first call, which for AudioPlayer.init was launch.
#
#   check-jni.sh APK JAVA_SRC_DIR
#
# A method belongs to the library its file loads with System.loadLibrary, or
# to libvolt. Libraries other than libvolt may be absent from an ABI: the Java
# side only loads them on supported devices.
set -euo pipefail

apk="$1"
src="$2"
nm=$(ls "${ANDROID_NDK_ROOT:?Set ANDROID_NDK_ROOT}"/toolchains/llvm/prebuilt/*/bin/llvm-nm | head -1)
libs=$(mktemp -d)
trap 'rm -rf "$libs"' EXIT
unzip -q "$apk" 'lib/*' -d "$libs"

python3 -I - "$src" "$libs/lib" "$nm" <<'PY'
import os, re, subprocess, sys

src, lib_root, nm = sys.argv[1:]

def mangle(name):
	return name.replace('_', '_1').replace('$', '_00024').replace('.', '_')

# lib name -> set of JNI symbols
expected = {}
token = re.compile(r'"(?:\\.|[^"\\])*"|//[^\n]*|/\*.*?\*/|\bclass\s+(\w+)|\bnative\s+[\w\[\]<>]+\s+(\w+)\s*\(|[{}]', re.S)
for root, _, files in os.walk(src):
	for name in files:
		if not name.endswith('.java'):
			continue
		text = open(os.path.join(root, name), encoding='utf-8').read()
		package = re.search(r'^package\s+([\w.]+);', text, re.M).group(1)
		loads = re.findall(r'System\.loadLibrary\("(\w+)"\)', text)
		lib = loads[0] if loads else 'volt'
		classes = []  # (name, brace depth of its body)
		pending = None
		depth = 0
		for m in token.finditer(text):
			t = m.group(0)
			if m.group(1):
				pending = m.group(1)
			elif m.group(2):
				owner = '$'.join(c for c, _ in classes)
				sym = 'Java_%s_%s' % (mangle(package + '.' + owner), mangle(m.group(2)))
				expected.setdefault(lib, set()).add(sym)
			elif t == '{':
				depth += 1
				if pending:
					classes.append((pending, depth))
					pending = None
			elif t == '}':
				if classes and classes[-1][1] == depth:
					classes.pop()
				depth -= 1

if not expected:
	sys.exit('No native methods found in ' + src)
failed = False
for abi in sorted(os.listdir(lib_root)):
	for lib, symbols in sorted(expected.items()):
		so = os.path.join(lib_root, abi, 'lib%s.so' % lib)
		if not os.path.exists(so):
			if lib == 'volt':
				print('Missing libvolt.so in ' + abi, file=sys.stderr)
				failed = True
			continue
		out = subprocess.run([nm, '-D', '--defined-only', so], check=True, capture_output=True, text=True).stdout
		exported = {line.split()[-1] for line in out.splitlines() if line.strip()}
		missing = sorted(symbols - exported)
		if missing:
			print('Missing JNI exports in %s/lib%s.so:\n  %s' % (abi, lib, '\n  '.join(missing)), file=sys.stderr)
			failed = True
sys.exit(1 if failed else 0)
PY
