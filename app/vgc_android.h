// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

#ifndef VOLT_VGC_ANDROID_H
#define VOLT_VGC_ANDROID_H

#if defined(__ANDROID__) && __has_include("vgc_platform.h")

#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif

#include <link.h>
#include <stdint.h>

typedef int (*VoltPhdrCallback)(struct dl_phdr_info *, size_t, void *);

struct VoltRootScan {
	VoltPhdrCallback callback;
	void *data;
};

// VGC normally scans only the first ELF object, Android's app_process.
// Volt's V and C globals live in the library that contains this function.
static int volt_scan_library(struct dl_phdr_info *info, size_t size, void *data) {
	uintptr_t marker = (uintptr_t)&volt_scan_library;
	for (int i = 0; i < info->dlpi_phnum; i++) {
		const ElfW(Phdr) *segment = &info->dlpi_phdr[i];
		uintptr_t start = info->dlpi_addr + segment->p_vaddr;
		if (segment->p_type == PT_LOAD && marker >= start && marker - start < segment->p_memsz) {
			struct VoltRootScan *scan = data;
			return scan->callback(info, size, scan->data);
		}
	}
	return 0;
}

static int volt_gc_iterate_phdr(VoltPhdrCallback callback, void *data) {
	struct VoltRootScan scan = {callback, data};
	return dl_iterate_phdr(volt_scan_library, &scan);
}

// This header is included before the generated V source. Limit the override
// to VGC's platform header so Android and other libraries keep normal lookup.
#define dl_iterate_phdr volt_gc_iterate_phdr
#include "vgc_platform.h"
#undef dl_iterate_phdr

#endif
#endif
