// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.content.Context;
import android.content.res.Configuration;
import android.content.res.Resources;
import android.os.LocaleList;

import java.io.FileInputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.Locale;

final class VoltLanguage {
	private VoltLanguage() {}

	static String systemLanguage() {
		LocaleList locales = Resources.getSystem().getConfiguration().getLocales();
		for (int i = 0; i < locales.size(); i++) {
			String language = locales.get(i).getLanguage();
			if (supported(language)) return language;
		}
		return "en";
	}

	private static boolean supported(String language) {
		return "en".equals(language) || "ru".equals(language) || "ja".equals(language);
	}

	static Context resources(Context context) {
		String language = systemLanguage();
		// Shared with the native UI and read directly by the connection process.
		try (FileInputStream file = context.openFileInput("interface-language")) {
			int first = file.read();
			int second = file.read();
			if (file.read() == -1) {
				String saved = new String(new byte[] {(byte) first, (byte) second}, StandardCharsets.US_ASCII);
				if (supported(saved)) language = saved;
			}
		} catch (IOException ignored) {}
		Configuration configuration = new Configuration();
		configuration.setLocale(Locale.forLanguageTag(language));
		return context.createConfigurationContext(configuration);
	}
}
