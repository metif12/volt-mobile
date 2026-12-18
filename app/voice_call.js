// Audio and video transport shared by the web client and the mobile call WebViews.
// A negotiated data channel carries each side's independent camera state.
function create_volt_voice_call(on_state, ice_servers = [], { prefer_earpiece = false, native_audio_routing = false, trickle = false, translate = (_key, english) => english, video = false } = {}) {
	const audio = document.createElement("audio");
	audio.autoplay = true;
	const audio_session = prefer_earpiece || native_audio_routing ? navigator.audioSession : undefined;
	const android = navigator.userAgentData?.platform === "Android" || /Android/i.test(navigator.userAgent);
	const local_video = video ? video_element("local") : undefined;
	const remote_video = video ? video_element("remote") : undefined;
	let previous_audio_session_type;
	let pc;
	let stream;
	let audio_sender;
	let audio_input = "";
	let speaker = false;
	let routing = Promise.resolve();
	let closed = false;
	let muted = false;
	let disconnect_timer;
	let finish_gathering;
	let has_relay = false;
	let negotiated = false;
	let video_transceiver;
	let channel;
	let camera;
	let camera_start;
	let camera_request = 0;
	let peer_camera = false;
	let video_state = "unavailable";

	function video_element(kind) {
		const element = document.createElement("video");
		element.className = "volt-call-video " + kind;
		element.autoplay = true;
		element.muted = true;
		element.playsInline = true;
		element.setAttribute("playsinline", "");
		element.hidden = true;
		return element;
	}

	function stop_capture(capture) {
		for (const track of capture?.getTracks() || []) track.stop();
	}

	function set_muted(value) {
		muted = value;
		for (const track of stream?.getAudioTracks() || []) track.enabled = !muted;
	}

	function update_connection() {
		if (closed) return;
		clearTimeout(disconnect_timer);
		const state = pc.connectionState || pc.iceConnectionState;
		if (state === "connected" || state === "completed") {
			on_state("connected");
		} else if (state === "failed") {
			on_state("error", translate("call_failed", "Could not connect the call"));
		} else if (state === "disconnected") {
			disconnect_timer = setTimeout(() => on_state("error", translate("call_connection_lost", "Call connection lost")), 8000);
		}
	}

	// Replace the microphone capture, keeping the call's sender and mute state.
	async function capture_audio(device_id) {
		const capture = await navigator.mediaDevices.getUserMedia({
			audio: device_id ? { deviceId: { exact: device_id }, echoCancellation: true } : true,
		}).catch(() => null);
		if (!capture || closed) {
			stop_capture(capture);
			return closed;
		}
		const previous = stream;
		stream = capture;
		audio_input = device_id;
		set_muted(muted);
		await audio_sender?.replaceTrack(stream.getAudioTracks()[0]).catch(() => {});
		stop_capture(previous);
		return true;
	}

	// Voice uses the earpiece and video uses the loudspeaker.
	async function route_audio() {
		const can_select_output = typeof audio.setSinkId === "function";
		if (closed || (!android && !can_select_output)) return;
		try {
			// Microphone permission lets browsers expose device labels.
			const devices = await navigator.mediaDevices.enumerateDevices();
			if (closed) return;
			// Chromium on Android exposes the paired call input and output as an audioinput.
			// Its default input uses the loudspeaker or a connected headset.
			const handset = android && devices.find(({ kind, deviceId, label }) =>
				kind === "audioinput" && deviceId && deviceId !== "default" && label === "Headset earpiece",
			);
			if (handset) {
				const input = speaker ? "" : handset.deviceId;
				const current = audio_input || stream.getAudioTracks()[0]?.getSettings().deviceId;
				if ((speaker ? audio_input : current) === input || await capture_audio(input)) return;
			}
			if (can_select_output) {
				// Select the route before signaling, while the call tap is still recent.
				const output = devices.find(({ kind, deviceId, label }) =>
					kind === "audiooutput" && deviceId && (speaker ? /\bspeaker\b/i : /\b(earpiece|receiver)\b/i).test(label),
				);
				if (output || speaker) await audio.setSinkId(output?.deviceId || "");
			}
		} catch {
			// The current route keeps the call working if another is unavailable.
		}
	}

	function reroute() {
		return routing = routing.then(route_audio);
	}

	function video_ready() {
		return negotiated && video_transceiver?.currentDirection === "sendrecv";
	}

	function update_video() {
		if (!video || closed) return;
		const remote = video_ready() && peer_camera;
		const state = camera ? (remote ? "both" : "local") : remote ? "remote" : video_ready() ? "off" : "unavailable";
		local_video.hidden = !camera;
		remote_video.hidden = !remote;
		if (state === video_state) return;
		video_state = state;
		if (remote) remote_video.play().catch(() => {});
		const use_speaker = !!camera || remote;
		if (prefer_earpiece && use_speaker !== speaker) {
			speaker = use_speaker;
			reroute();
		}
		on_state("video", state);
	}

	function send_camera_state() {
		if (channel?.readyState === "open") channel.send(JSON.stringify({ camera: !!camera }));
	}

	function receive_camera_state({ data }) {
		let message;
		try {
			message = JSON.parse(data);
		} catch {
			return;
		}
		if (closed || typeof message?.camera !== "boolean") return;
		peer_camera = message.camera;
		update_video();
	}

	function stop_camera() {
		camera_request++;
		const capture = camera;
		if (!capture) return;
		camera = undefined;
		video_transceiver?.sender.replaceTrack(null).catch(() => {});
		stop_capture(capture);
		local_video.srcObject = null;
		send_camera_state();
		update_video();
	}

	function camera_unavailable() {
		if (negotiated && !video_ready()) {
			return new Error(translate("call_video_unsupported", "The other person needs to update Volt to use video"));
		}
	}

	async function start_camera() {
		const unavailable = camera_unavailable();
		if (unavailable) throw unavailable;
		const request = ++camera_request;
		let capture;
		try {
			capture = await navigator.mediaDevices.getUserMedia({
				video: { facingMode: "user", width: { ideal: 1280 }, height: { ideal: 720 }, frameRate: { ideal: 30, max: 30 } },
			});
		} catch (err) {
			if (closed || request !== camera_request) return false;
			throw new Error(err.name === "NotAllowedError" ? translate("camera_permissions", "Camera permission is required") : translate("camera_open_failed", "Could not open the camera"));
		}
		let unavailable_now = camera_unavailable();
		if (closed || request !== camera_request || unavailable_now) {
			stop_capture(capture);
			if (!closed && request === camera_request) throw unavailable_now;
			return false;
		}
		const [track] = capture.getVideoTracks();
		try {
			await video_transceiver.sender.replaceTrack(track);
		} catch {
			stop_capture(capture);
			if (closed || request !== camera_request) return false;
			throw new Error(translate("camera_open_failed", "Could not open the camera"));
		}
		unavailable_now = camera_unavailable();
		if (closed || request !== camera_request || unavailable_now) {
			stop_capture(capture);
			if (closed) return false;
			const sender = video_transceiver.sender;
			if (sender.track === track) sender.replaceTrack(null).catch(() => {});
			if (request === camera_request) throw unavailable_now;
			return false;
		}
		camera = capture;
		track.addEventListener("ended", () => {
			if (camera === capture) stop_camera();
		});
		local_video.srcObject = capture;
		local_video.play().catch(() => {});
		send_camera_state();
		update_video();
		return true;
	}

	async function set_camera(on) {
		if (!video || closed || !video_transceiver) return false;
		if (!on) {
			stop_camera();
			return false;
		}
		if (camera) return true;
		return camera_start ??= start_camera().finally(() => { camera_start = undefined; });
	}

	function negotiation_finished() {
		negotiated = true;
		if (camera && !video_ready()) {
			stop_camera();
			on_state("notice", translate("call_video_unsupported", "The other person needs to update Volt to use video"));
		}
		update_video();
	}

	async function prepare(on_microphone_ready) {
		if (!navigator.mediaDevices?.getUserMedia || !window.RTCPeerConnection) {
			throw new Error(translate("call_unsupported", "Voice calls need a browser with microphone and WebRTC support"));
		}
		if (audio_session) {
			previous_audio_session_type = audio_session.type;
			audio_session.type = "play-and-record";
		}
		try {
			stream = await navigator.mediaDevices.getUserMedia({ audio: true });
		} catch (err) {
			throw new Error(err.name === "NotAllowedError" ? translate("microphone_permissions", "Microphone permission is required") : translate("microphone_open_failed", "Could not open the microphone"));
		}
		if (closed) {
			stop_capture(stream);
			throw new Error(translate("call_ended", "Call ended"));
		}
		on_microphone_ready?.();
		if (prefer_earpiece) await reroute();
		const relay_servers = await ice_servers;
		if (closed) throw new Error(translate("call_ended", "Call ended"));

		set_muted(muted);
		has_relay = relay_servers.length > 0;
		pc = new RTCPeerConnection({
			iceServers: [{ urls: "stun:stun.l.google.com:19302" }, ...relay_servers],
			// Audio, video and camera state share one transport and one set of candidates.
			...(video && { bundlePolicy: "max-bundle" }),
		});
		[audio_sender] = stream.getAudioTracks().map((track) => pc.addTrack(track, stream));
		pc.ontrack = ({ track }) => {
			if (closed) return;
			if (track.kind === "audio") {
				audio.srcObject = new MediaStream([track]);
				document.body.appendChild(audio);
				audio.play().catch(() => {}); // Autoplay may wait for microphone capture.
			} else if (track.kind === "video" && remote_video) {
				remote_video.srcObject = new MediaStream([track]);
			}
		};
		pc.onconnectionstatechange = update_connection;
		if (!pc.connectionState) pc.oniceconnectionstatechange = update_connection;
		if (video) {
			channel = pc.createDataChannel("volt-call", { negotiated: true, id: 0 });
			channel.onopen = send_camera_state;
			channel.onmessage = receive_camera_state;
		}
	}

	// Web DMs send the first batch in the SDP and trickle slower routes separately.
	// Mobile and guest rooms still need the whole candidate list in the SDP.
	async function describe(description) {
		await pc.setLocalDescription(description);
		if (pc.iceGatheringState !== "complete" && !closed) {
			await new Promise((resolve) => {
				const timer = setTimeout(done, trickle ? 500 : has_relay ? 10000 : 5000);
				function done() {
					clearTimeout(timer);
					pc.removeEventListener("icegatheringstatechange", changed);
					finish_gathering = null;
					resolve();
				}
				function changed() {
					if (pc.iceGatheringState === "complete") done();
				}
				finish_gathering = done;
				pc.addEventListener("icegatheringstatechange", changed);
			});
		}
		if (closed) throw new Error(translate("call_ended", "Call ended"));
		if (trickle) {
			pc.onicecandidate = ({ candidate }) => {
				if (!closed && candidate?.candidate) on_state("candidate", JSON.stringify(candidate));
			};
		}
		return pc.localDescription.sdp;
	}

	return {
		local_video,
		remote_video,
		// `{ camera: true }` opens the camera while the call rings.
		async offer(options) {
			await prepare(options?.on_microphone_ready);
			if (video) {
				video_transceiver = pc.addTransceiver("video", { direction: "sendrecv", streams: [stream] });
				if (options?.camera === true) set_camera(true).catch((err) => on_state("notice", err.message));
			}
			return describe(await pc.createOffer());
		},
		async answer(sdp) {
			await prepare();
			await pc.setRemoteDescription({ type: "offer", sdp });
			if (video) {
				// Callers without video support offer no video section.
				video_transceiver = pc.getTransceivers().find(({ mid, receiver }) => mid !== null && receiver.track.kind === "video");
				if (video_transceiver) video_transceiver.direction = "sendrecv";
			}
			const answer = await describe(await pc.createAnswer());
			negotiation_finished();
			return answer;
		},
		async apply_answer(sdp) {
			await pc.setRemoteDescription({ type: "answer", sdp });
			negotiation_finished();
		},
		async add_candidate(description) {
			if (!closed) await pc.addIceCandidate(JSON.parse(description));
		},
		set_muted,
		// Resolves with whether the camera is on. Rejects with a displayable message.
		set_camera,
		close() {
			if (closed) return;
			closed = true;
			clearTimeout(disconnect_timer);
			finish_gathering?.();
			camera_request++;
			stop_capture(camera);
			camera = undefined;
			pc?.close();
			stop_capture(stream);
			audio.srcObject = null;
			audio.remove();
			for (const element of [local_video, remote_video]) {
				if (!element) continue;
				element.srcObject = null;
				element.remove();
			}
			if (previous_audio_session_type !== undefined) audio_session.type = previous_audio_session_type;
		},
	};
}
