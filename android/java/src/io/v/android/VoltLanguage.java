package im.volt.android;

import android.content.Context;
import android.content.res.Configuration;
import android.content.res.Resources;
import android.os.LocaleList;

import java.io.FileInputStream;
import java.io.IOException;
import java.util.Locale;

final class VoltLanguage {
	private VoltLanguage() {}

	static boolean systemUsesRussian() {
		LocaleList locales = Resources.getSystem().getConfiguration().getLocales();
		for (int i = 0; i < locales.size(); i++) {
			String language = locales.get(i).getLanguage();
			if ("ru".equals(language)) return true;
			if ("en".equals(language)) return false;
		}
		return false;
	}

	static Context resources(Context context) {
		boolean russian = systemUsesRussian();
		// Shared with the native UI and read directly by the connection process.
		try (FileInputStream file = context.openFileInput("interface-language")) {
			int first = file.read();
			int second = file.read();
			if (file.read() == -1) {
				if (first == 'r' && second == 'u') russian = true;
				if (first == 'e' && second == 'n') russian = false;
			}
		} catch (IOException ignored) {}
		Configuration configuration = new Configuration();
		configuration.setLocale(russian ? new Locale("ru") : Locale.ENGLISH);
		return context.createConfigurationContext(configuration);
	}
}
