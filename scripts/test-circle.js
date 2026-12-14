// Run with node scripts/test-circle.js. The recorder is embedded on both platforms.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const html = fs.readFileSync(__dirname + '/../app/circle.html', 'utf8');
const script = html.split('<script>')[1].split('</script>')[0];
new vm.Script(script);
const timedClip = vm.runInNewContext(script.slice(script.indexOf('function timedClip'), script.indexOf('send.onclick')) + '\ntimedClip');

// WebView 124 emits an unknown-length Segment followed by Info with a
// timecode scale and two Chrome identification strings, but no duration.
const source = Buffer.from(
	'1a45dfa39f4286810142f7810142f2810442f381084282847765626d4287810442858102' +
	'1853806701ffffffffffffff1549a966992ad7b1830f42404d80864368726f6d65' +
	'5741864368726f6d651654ae6b', 'hex');
const result = Buffer.from(timedClip(source, 8870));
assert.equal(result.length, source.length + 11);
assert.equal(result[52], 0xa4);
assert.equal(result.readDoubleBE(81), 8870);
assert.deepEqual(result.subarray(-4), source.subarray(-4));
for (const data of [Buffer.from('0000ftypisom'), source.subarray(0, 60)]) {
	assert.equal(timedClip(data, 8870), data);
}

// Exercise the actual capture function with a camera returning an unexpected lens.
async function checkCamera() {
	let reported = 'user', stopped = false;
	const video = {play: async () => {}};
	const track = {getSettings: () => ({facingMode: reported}), stop: () => { stopped = true; }};
	const camera = {getTracks: () => [track], getVideoTracks: () => [track]};
	const context = {
		video, camera: null, closing: false, document: {body: {style: {}}},
		torch: {classList: {remove() {}}},
		navigator: {mediaDevices: {getUserMedia: async options => {
			assert.equal(options.video.facingMode.exact, 'environment');
			return camera;
		}}},
	};
	const openCamera = vm.runInNewContext(script.slice(script.indexOf('async function openCamera'),
		script.indexOf('torch.onclick')) + '\nopenCamera', context);
	for (reported of ['user', undefined]) {
		stopped = false;
		await assert.rejects(openCamera(false), /direction/);
		assert(stopped);
		assert.equal(video.srcObject, undefined);
	}
	reported = 'environment';
	await openCamera(false);
	assert.equal(video.srcObject, camera);
}
checkCamera().catch(error => { console.error(error); process.exitCode = 1; });
