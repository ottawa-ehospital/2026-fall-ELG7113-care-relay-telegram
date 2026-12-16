import 'dart:typed_data';

/// Size of the canonical RIFF/WAVE header written by [pcm16ToWav].
const kWavHeaderBytes = 44;

/// Wraps raw little-endian 16-bit PCM samples in a 44-byte WAV (RIFF) header, so the backend (Whisper) can read the
/// recording as an ordinary audio/wav file. Pure Dart: no files, works on iOS, Android and web.
Uint8List pcm16ToWav(Uint8List pcm, {int sampleRate = 16000, int channels = 1}) {
  const bitsPerSample = 16;
  final blockAlign = channels * bitsPerSample ~/ 8;
  final byteRate = sampleRate * blockAlign;
  // a WAV data chunk holds whole sample frames: drop a trailing partial frame if a chunk boundary split one
  final dataLen = pcm.length - pcm.length % blockAlign;
  final out = Uint8List(kWavHeaderBytes + dataLen);
  final h = ByteData.view(out.buffer);
  void ascii(int at, String s) {
    for (var i = 0; i < s.length; i++) {
      out[at + i] = s.codeUnitAt(i);
    }
  }

  ascii(0, 'RIFF');
  h.setUint32(4, 36 + dataLen, Endian.little); // file size minus the first 8 bytes
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  h.setUint32(16, 16, Endian.little); // fmt chunk size (PCM)
  h.setUint16(20, 1, Endian.little); // audio format 1 = PCM
  h.setUint16(22, channels, Endian.little);
  h.setUint32(24, sampleRate, Endian.little);
  h.setUint32(28, byteRate, Endian.little);
  h.setUint16(32, blockAlign, Endian.little);
  h.setUint16(34, bitsPerSample, Endian.little);
  ascii(36, 'data');
  h.setUint32(40, dataLen, Endian.little);
  out.setRange(kWavHeaderBytes, kWavHeaderBytes + dataLen, pcm);
  return out;
}

/// Seconds of audio in [pcmBytes] bytes of 16-bit PCM.
double pcm16Seconds(int pcmBytes, {int sampleRate = 16000, int channels = 1}) => pcmBytes / (sampleRate * channels * 2);

/// Bytes of 16-bit PCM that hold [duration] of audio (whole sample frames).
int pcm16Bytes(Duration duration, {int sampleRate = 16000, int channels = 1}) =>
    duration.inMicroseconds * sampleRate ~/ Duration.microsecondsPerSecond * channels * 2;

/// Whether [pcmBytes] of captured 16-bit PCM reach [cap]. The recording limit counts audio actually captured, not
/// time on the clock: a take paused by a call or by leaving the app does not use up the limit.
bool pcm16CapReached(int pcmBytes, Duration cap, {int sampleRate = 16000, int channels = 1}) =>
    pcmBytes >= pcm16Bytes(cap, sampleRate: sampleRate, channels: channels);

/// "0:07", "1:30": a duration in seconds as m:ss.
String mss(num seconds) {
  final s = seconds.round();
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}
