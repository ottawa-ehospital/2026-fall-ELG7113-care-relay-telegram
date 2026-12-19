import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:surgical_consult_assistant/services/wav.dart';

void main() {
  String ascii(Uint8List b, int at) => String.fromCharCodes(b.sublist(at, at + 4));

  test('pcm16ToWav writes a 44-byte RIFF/WAVE PCM header', () {
    final pcm = Uint8List.fromList(List.generate(32000, (i) => i % 256)); // 1 s at 16 kHz mono
    final wav = pcm16ToWav(pcm);
    final h = ByteData.view(wav.buffer);
    expect(wav.length, 44 + 32000);
    expect(ascii(wav, 0), 'RIFF');
    expect(h.getUint32(4, Endian.little), 36 + 32000);
    expect(ascii(wav, 8), 'WAVE');
    expect(ascii(wav, 12), 'fmt ');
    expect(h.getUint32(16, Endian.little), 16);
    expect(h.getUint16(20, Endian.little), 1); // PCM
    expect(h.getUint16(22, Endian.little), 1); // mono
    expect(h.getUint32(24, Endian.little), 16000);
    expect(h.getUint32(28, Endian.little), 32000); // byte rate
    expect(h.getUint16(32, Endian.little), 2); // block align
    expect(h.getUint16(34, Endian.little), 16); // bits per sample
    expect(ascii(wav, 36), 'data');
    expect(h.getUint32(40, Endian.little), 32000);
    expect(wav.sublist(44), pcm);
  });

  test('stereo / other rates and a trailing partial frame', () {
    final wav = pcm16ToWav(Uint8List(4001), sampleRate: 44100, channels: 2);
    final h = ByteData.view(wav.buffer);
    expect(h.getUint16(22, Endian.little), 2);
    expect(h.getUint32(24, Endian.little), 44100);
    expect(h.getUint32(28, Endian.little), 44100 * 4);
    expect(h.getUint16(32, Endian.little), 4);
    expect(h.getUint32(40, Endian.little), 4000); // whole frames only
    expect(wav.length, 44 + 4000);
  });

  test('empty input still gives a valid header', () {
    final wav = pcm16ToWav(Uint8List(0));
    expect(wav.length, 44);
    expect(ByteData.view(wav.buffer).getUint32(40, Endian.little), 0);
  });

  test('durations', () {
    expect(pcm16Seconds(32000), 1.0);
    expect(pcm16Seconds(16000 * 2 * 7 + 6400), closeTo(7.2, 1e-9));
    expect(mss(7.2), '0:07');
    expect(mss(90), '1:30');
    expect(mss(120), '2:00');
  });

  test('the 2-minute limit counts captured audio, not time on the clock', () {
    const cap = Duration(minutes: 2);
    expect(pcm16Bytes(cap), 120 * 16000 * 2);
    expect(pcm16Bytes(const Duration(seconds: 1), sampleRate: 44100, channels: 2), 44100 * 4);
    expect(pcm16CapReached(0, cap), isFalse);
    expect(pcm16CapReached(119 * 32000, cap), isFalse); // 1:59 captured, however long the take has been open
    expect(pcm16CapReached(120 * 32000 - 1, cap), isFalse);
    expect(pcm16CapReached(120 * 32000, cap), isTrue);
    expect(pcm16CapReached(130 * 32000, cap), isTrue);
    expect(pcm16CapReached(60 * 44100 * 2, const Duration(minutes: 1), sampleRate: 44100), isTrue);
  });
}
