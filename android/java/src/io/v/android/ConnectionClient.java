// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.ServiceConnection;
import android.os.Bundle;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.Message;
import android.os.Messenger;
import android.os.ParcelFileDescriptor;
import android.os.RemoteException;
import android.os.SystemClock;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.util.ArrayDeque;

// The activity's counterpart to the service. The render thread posts control
// changes through the main looper. A V worker pulls frames for decryption.
final class ConnectionClient implements ServiceConnection {
	private final Context context;
	private final ArrayDeque<Bundle> frames = new ArrayDeque<>();
	private Messenger receiver;
	private Messenger service;
	private boolean bound;
	private boolean foreground;
	private int viewing;
	private int session;
	private boolean enabled;
	private int binding;

	ConnectionClient(Context context) {
		this.context = context;
	}

	void setEnabled(boolean run, int generation) {
		synchronized (frames) {
			enabled = run;
			session = generation;
			if (!run) {
				for (Bundle data : frames) closeFrame(data);
				frames.clear();
				frames.notifyAll();
			}
		}
	}

	void connect(boolean run) {
		Intent intent = new Intent(context, ConnectionService.class);
		if (run) {
			ConnectionService.start(context);
			if (!bound) {
				final int identity = ++binding;
				receiver = new Messenger(new Handler(Looper.getMainLooper(), new Handler.Callback() {
					@Override
					public boolean handleMessage(Message message) {
						onFrame(identity, message.getData());
						return true;
					}
				}));
				bound = context.bindService(intent, this, Context.BIND_AUTO_CREATE);
			}
		} else {
			detach();
			context.stopService(intent);
		}
	}

	void detach() {
		binding++;
		if (bound) context.unbindService(this);
		bound = false;
		service = null;
		receiver = null;
	}

	void setForeground(boolean visible) {
		foreground = visible;
		updateState();
	}

	void setViewing(int value) {
		viewing = value;
		updateState();
	}

	private void updateState() {
		if (service == null) return;
		Message message = Message.obtain(null, ConnectionService.CLIENT_STATE, foreground ? 1 : 0, viewing);
		message.replyTo = receiver;
		send(message);
	}

	void seenChat(int chatId) {
		send(Message.obtain(null, ConnectionService.SEEN_CHAT, chatId, 0));
	}

	void setCallRing(String id, boolean ringing) {
		Message message = Message.obtain(null, ConnectionService.CALL_RING_STATE, ringing ? 1 : 0, 0);
		message.getData().putString("call", id);
		send(message);
	}

	private void send(Message message) {
		if (service == null) return;
		try {
			service.send(message);
		} catch (RemoteException e) {
			// onServiceConnected will resend the client state after a restart.
		}
	}

	private void onFrame(int identity, Bundle data) {
		synchronized (frames) {
			if (enabled && binding == identity) {
				frames.addLast(data);
				frames.notifyAll();
			} else {
				closeFrame(data);
			}
		}
	}

	private static void closeFrame(Bundle data) {
		ParcelFileDescriptor file = data.getParcelable("file");
		if (file != null) {
			try { file.close(); } catch (IOException ignored) {}
		}
	}

	byte[] nextFrame(int generation) {
		Bundle data;
		synchronized (frames) {
			long deadline = SystemClock.elapsedRealtime() + 1000;
			while (enabled && session == generation && frames.isEmpty()) {
				long wait = deadline - SystemClock.elapsedRealtime();
				if (wait <= 0) return null;
				try {
					frames.wait(wait);
				} catch (InterruptedException e) {
					Thread.currentThread().interrupt();
					return null;
				}
			}
			if (!enabled || session != generation) return null;
			data = frames.removeFirst();
		}
		ParcelFileDescriptor file = data.getParcelable("file");
		if (file == null) return data.getByteArray("frame");
		try (ParcelFileDescriptor.AutoCloseInputStream in = new ParcelFileDescriptor.AutoCloseInputStream(file)) {
			ByteArrayOutputStream out = new ByteArrayOutputStream();
			byte[] buffer = new byte[8192];
			for (int size; (size = in.read(buffer)) != -1;) {
				out.write(buffer, 0, size);
			}
			return out.toByteArray();
		} catch (IOException e) {
			android.util.Log.w("Volt", "Could not read live message", e);
			return null;
		}
	}

	@Override
	public void onServiceConnected(ComponentName name, IBinder binder) {
		if (!bound) return;
		service = new Messenger(binder);
		updateState();
	}

	@Override
	public void onServiceDisconnected(ComponentName name) {
		service = null;
	}
}
