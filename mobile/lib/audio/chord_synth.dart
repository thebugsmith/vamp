import 'dart:math';
import 'dart:typed_data';

import '../models/app_settings.dart';
import '../music/chord_voicings.dart';

/// Pure-Dart Karplus-Strong plucked-string chord synthesizer.
///
/// Generates a 16-bit mono PCM WAV buffer with staggered string plucks,
/// gentle low-pass string damping, smooth attack/release envelopes, and
/// peak normalization so preview chords never clip.
Uint8List synthesizeChordWav(
  ChordVoicing voicing, {
  InstrumentType instrument = InstrumentType.guitar,
  int sampleRate = 22050,
  double durationSec = 1.6,
  int staggerMs = 26,
}) {
  final safeRate = sampleRate.clamp(8000, 48000);
  final totalSamples = max(1, (durationSec * safeRate).round());
  final mix = Float64List(totalSamples);

  final openMidi =
      instrument == InstrumentType.guitar ? guitarOpenMidi : ukuleleOpenMidi;
  final staggerSamples = max(0, (staggerMs * safeRate / 1000.0).round());

  // Collect sounded strings in low-to-high strum order.
  final soundedMidis = <int>[];
  for (var i = 0; i < voicing.frets.length && i < openMidi.length; i++) {
    final fret = voicing.frets[i];
    if (fret >= 0) {
      soundedMidis.add(openMidi[i] + fret);
    }
  }

  // Deterministic seed keeps synthesis repeatable across runs and tests.
  final seed = soundedMidis.fold<int>(17, (acc, m) => acc * 31 + m);
  final rng = Random(seed);

  final baseDamping = instrument == InstrumentType.ukulele ? 0.992 : 0.9955;
  final attackSamples = max(1, (0.004 * safeRate).round());
  final releaseSamples = max(1, (0.12 * safeRate).round());

  for (var sIdx = 0; sIdx < soundedMidis.length; sIdx++) {
    final midi = soundedMidis[sIdx];
    final freq = 440.0 * pow(2.0, (midi - 69) / 12.0);
    final delayLen = max(2, (safeRate / freq).round());
    final onset = sIdx * staggerSamples;
    if (onset >= totalSamples) break;

    final buffer = Float64List(delayLen);
    // Warm the excitation noise with a one-pole filter to sound plucked, not harsh.
    var prevNoise = 0.0;
    final brightness = instrument == InstrumentType.ukulele ? 0.45 : 0.65;
    for (var i = 0; i < delayLen; i++) {
      final raw = rng.nextDouble() * 2.0 - 1.0;
      prevNoise = prevNoise * (1.0 - brightness) + raw * brightness;
      buffer[i] = prevNoise;
    }

    // Lower strings sustain slightly longer than higher treble strings.
    final pitchNorm = ((midi - 40.0) / 40.0).clamp(0.0, 1.0);
    final damping = baseDamping - pitchNorm * 0.003;
    final gain = 0.95 - sIdx * 0.04;

    var bufIdx = 0;
    var prevSample = 0.0;
    final remaining = totalSamples - onset;
    for (var i = 0; i < remaining; i++) {
      final current = buffer[bufIdx];
      final nextIdx = (bufIdx + 1) % delayLen;
      final filtered = 0.5 * (current + buffer[nextIdx]) * damping;
      buffer[bufIdx] = filtered;
      bufIdx = nextIdx;

      // Subtle body smoothing.
      final smooth = 0.75 * current + 0.25 * prevSample;
      prevSample = smooth;

      var env = 1.0;
      if (i < attackSamples) {
        env = i / attackSamples;
      } else if (i > remaining - releaseSamples) {
        env = ((remaining - i) / releaseSamples).clamp(0.0, 1.0);
      }
      mix[onset + i] += smooth * gain * env;
    }
  }

  // Global soft fade-out at the very end to avoid clicks.
  final tailFade = min(totalSamples, (0.04 * safeRate).round());
  for (var i = 0; i < tailFade; i++) {
    mix[totalSamples - 1 - i] *= i / tailFade;
  }

  // Peak normalize to 0.85 so output has headroom and never clips.
  var peak = 0.0;
  for (var i = 0; i < totalSamples; i++) {
    final a = mix[i].abs();
    if (a > peak) peak = a;
  }
  final scale = peak > 1e-6 ? 0.85 / peak : 0.0;

  return _encodePcm16MonoWav(mix, safeRate, scale);
}

Uint8List _encodePcm16MonoWav(Float64List samples, int sampleRate, double scale) {
  final numSamples = samples.length;
  final dataByteLength = numSamples * 2;
  final fileByteLength = 44 + dataByteLength;

  final bytes = ByteData(fileByteLength);
  // RIFF header.
  _writeAscii(bytes, 0, 'RIFF');
  bytes.setUint32(4, 36 + dataByteLength, Endian.little);
  _writeAscii(bytes, 8, 'WAVE');

  // fmt chunk.
  _writeAscii(bytes, 12, 'fmt ');
  bytes.setUint32(16, 16, Endian.little); // PCM chunk size
  bytes.setUint16(20, 1, Endian.little); // AudioFormat = PCM
  bytes.setUint16(22, 1, Endian.little); // NumChannels = 1 (mono)
  bytes.setUint32(24, sampleRate, Endian.little);
  bytes.setUint32(28, sampleRate * 2, Endian.little); // ByteRate
  bytes.setUint16(32, 2, Endian.little); // BlockAlign
  bytes.setUint16(34, 16, Endian.little); // BitsPerSample

  // data chunk.
  _writeAscii(bytes, 36, 'data');
  bytes.setUint32(40, dataByteLength, Endian.little);

  for (var i = 0; i < numSamples; i++) {
    final v = (samples[i] * scale).clamp(-1.0, 1.0);
    final pcm = (v * 32767.0).round().clamp(-32768, 32767);
    bytes.setInt16(44 + i * 2, pcm, Endian.little);
  }

  return bytes.buffer.asUint8List();
}

void _writeAscii(ByteData data, int offset, String text) {
  for (var i = 0; i < text.length; i++) {
    data.setUint8(offset + i, text.codeUnitAt(i));
  }
}
