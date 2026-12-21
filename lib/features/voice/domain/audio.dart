/// Audio helpers that need no plugins: voice activity detection on 16 kHz
/// 16-bit PCM, and a small compressed clip format for the audit trail.
library;

import 'dart:math' as math;
import 'dart:typed_data';

const kSampleRate = 16000;

/// 30 ms frames.
const kFrameSamples = 480;
const kFrameBytes = kFrameSamples * 2;

enum VadEvent { speechStart, speechEnd, noSpeech, maxLength }

/// Energy-based voice activity detector with an adaptive noise floor, so a
/// noisy shop (fan, traffic, other customers) does not count as speech.
///
/// Feed 30 ms frames; it reports when speech starts, when the speaker has
/// stopped ([endSilence] of quiet), or a timeout.
class Vad {
  Vad({
    this.startFrames = 4,
    this.endSilence = const Duration(milliseconds: 800),
    this.noSpeechTimeout = const Duration(seconds: 5),
    this.maxSpeech = const Duration(seconds: 8),
    this.marginDb = 10,
    this.minSpeechDb = -50,
    double? initialFloorDb,
  }) : _floor = initialFloorDb;

  /// Loud frames (of the last 6) needed to call it speech (4 = 120 ms).
  final int startFrames;
  final Duration endSilence;
  final Duration noSpeechTimeout;
  final Duration maxSpeech;

  /// Speech must be this much louder than the background.
  final double marginDb;

  /// ...and at least this loud (dBFS), so a silent room is not "speech".
  final double minSpeechDb;

  double? _floor;
  final _recent = <bool>[];
  int _frames = 0;
  int _speechFrames = 0;
  int _quietFrames = 0;
  bool _inSpeech = false;
  bool _done = false;

  bool get inSpeech => _inSpeech;
  bool get isDone => _done;
  double get noiseFloorDb => _floor ?? -90;
  Duration get speechLength => Duration(milliseconds: _speechFrames * 30);

  static int _ms(Duration d) => d.inMilliseconds ~/ 30;

  /// Loudness of one frame in dBFS (0 = full scale, -90 = digital silence).
  static double frameDb(Int16List frame) {
    if (frame.isEmpty) return -90;
    var sum = 0.0;
    for (final s in frame) {
      sum += s * s;
    }
    final rms = math.sqrt(sum / frame.length);
    return rms < 1 ? -90 : 20 * math.log(rms / 32768) / math.ln10;
  }

  /// Processes one 30 ms frame. Returns an event, or null.
  VadEvent? add(Int16List frame) {
    if (_done) return null;
    _frames++;
    final db = frameDb(frame);

    // Noise floor: drops fast to quiet frames, rises slowly outside speech.
    final floor = _floor;
    if (floor == null) {
      _floor = db;
    } else if (db < floor) {
      _floor = floor + (db - floor) * 0.5;
    } else if (!_inSpeech) {
      _floor = floor + (db - floor) * 0.02;
    }

    final loud = db > math.max(noiseFloorDb + marginDb, minSpeechDb);
    _recent.add(loud);
    if (_recent.length > 6) _recent.removeAt(0);

    if (!_inSpeech) {
      if (_recent.where((l) => l).length >= startFrames) {
        _inSpeech = true;
        _speechFrames = _recent.length;
        _quietFrames = 0;
        return VadEvent.speechStart;
      }
      if (_frames >= _ms(noSpeechTimeout)) {
        _done = true;
        return VadEvent.noSpeech;
      }
      return null;
    }

    _speechFrames++;
    // Ending needs a smaller margin than starting (hysteresis).
    final quiet = db < math.max(noiseFloorDb + marginDb * 0.6, minSpeechDb);
    _quietFrames = quiet ? _quietFrames + 1 : 0;
    if (_quietFrames >= _ms(endSilence)) {
      _done = true;
      return VadEvent.speechEnd;
    }
    if (_speechFrames >= _ms(maxSpeech)) {
      _done = true;
      return VadEvent.maxLength;
    }
    return null;
  }
}

/// Splits a byte stream into whole 30 ms frames.
class FrameSplitter {
  final _pending = BytesBuilder(copy: false);

  List<Int16List> add(Uint8List bytes) {
    _pending.add(bytes);
    final all = _pending.takeBytes();
    final whole = all.length - all.length % kFrameBytes;
    final frames = <Int16List>[];
    for (var o = 0; o < whole; o += kFrameBytes) {
      frames.add(Int16List.sublistView(Uint8List.fromList(all.sublist(o, o + kFrameBytes))));
    }
    if (whole < all.length) _pending.add(all.sublist(whole));
    return frames;
  }
}

/// G.711 mu-law: 8-bit log-compressed samples (telephone quality, ~4x smaller
/// than 16-bit PCM). Plenty to hear what was said in an audit.
int linearToMulaw(int sample) {
  const bias = 0x84;
  const clip = 32635;
  var s = sample;
  final sign = s < 0 ? 0x80 : 0;
  if (s < 0) s = -s;
  if (s > clip) s = clip;
  s += bias;
  var exponent = 7;
  for (var mask = 0x4000; (s & mask) == 0 && exponent > 0; mask >>= 1) {
    exponent--;
  }
  final mantissa = (s >> (exponent + 3)) & 0x0F;
  return ~(sign | (exponent << 4) | mantissa) & 0xFF;
}

int mulawToLinear(int u) {
  final v = ~u & 0xFF;
  final sign = v & 0x80;
  final exponent = (v >> 4) & 0x07;
  final mantissa = v & 0x0F;
  final s = (((mantissa << 3) + 0x84) << exponent) - 0x84;
  return sign != 0 ? -s : s;
}

/// 16 kHz 16-bit mono PCM -> 8 kHz mu-law WAV (10 s = ~80 KB instead of 320 KB).
Uint8List encodeMulawWav(Int16List pcm16k) {
  final n = pcm16k.length ~/ 2;
  final data = Uint8List(n);
  for (var i = 0; i < n; i++) {
    // Average pairs: a crude low-pass before halving the sample rate.
    data[i] = linearToMulaw((pcm16k[2 * i] + pcm16k[2 * i + 1]) ~/ 2);
  }
  const rate = 8000;
  final header = ByteData(58);
  void str(int o, String s) {
    for (var i = 0; i < s.length; i++) {
      header.setUint8(o + i, s.codeUnitAt(i));
    }
  }

  str(0, 'RIFF');
  final pad = n.isOdd ? 1 : 0; // RIFF chunks are word-aligned
  header.setUint32(4, 50 + n + pad, Endian.little);
  str(8, 'WAVE');
  str(12, 'fmt ');
  header.setUint32(16, 18, Endian.little); // non-PCM fmt chunk carries cbSize
  header.setUint16(20, 7, Endian.little); // WAVE_FORMAT_MULAW
  header.setUint16(22, 1, Endian.little); // mono
  header.setUint32(24, rate, Endian.little);
  header.setUint32(28, rate, Endian.little); // bytes per second
  header.setUint16(32, 1, Endian.little); // block align
  header.setUint16(34, 8, Endian.little); // bits per sample
  header.setUint16(36, 0, Endian.little); // cbSize
  str(38, 'fact');
  header.setUint32(42, 4, Endian.little);
  header.setUint32(46, n, Endian.little);
  str(50, 'data');
  header.setUint32(54, n, Endian.little);
  return (BytesBuilder(copy: false)
        ..add(header.buffer.asUint8List())
        ..add(data)
        ..add(Uint8List(pad)))
      .takeBytes();
}

/// Keeps the last [maxSamples] of audio (pre-roll before speech starts, and
/// the clip itself, capped at 10 s).
class PcmRing {
  PcmRing(this.maxSamples);
  final int maxSamples;
  final _frames = <Int16List>[];
  int _samples = 0;

  void add(Int16List frame) {
    _frames.add(frame);
    _samples += frame.length;
    while (_samples > maxSamples && _frames.isNotEmpty) {
      _samples -= _frames.removeAt(0).length;
    }
  }

  int get length => _samples;

  Int16List toPcm() {
    final out = Int16List(_samples);
    var o = 0;
    for (final f in _frames) {
      out.setAll(o, f);
      o += f.length;
    }
    return out;
  }

  Uint8List toBytes() => toPcm().buffer.asUint8List();

  void clear() {
    _frames.clear();
    _samples = 0;
  }
}
