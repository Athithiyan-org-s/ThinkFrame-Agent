// Browser-only PCM conversion. No credentials, object URLs or network access.
self.onmessage = async ({ data }) => {
  try {
    if (data.score) return renderScore(data.score);
    const { start, end, normalize, mono } = data;
    let buffer = data.buffer;
    if (!(buffer instanceof ArrayBuffer) || buffer.byteLength > 33554432)
      throw Error();
    if (data.mp3) {
      if (
        typeof self.AudioDecoder === 'undefined' ||
        typeof self.EncodedAudioChunk === 'undefined'
      ) {
        self.postMessage({ error: 'codec' });
        return;
      }
      buffer = await decodeMp3(buffer);
    }
    const input = new DataView(buffer);
    const u32 = (index) => input.getUint32(index, true);
    const u16 = (index) => input.getUint16(index, true);
    const tag = (index) =>
      String.fromCharCode(...new Uint8Array(buffer, index, 4));
    if (
      tag(0) !== 'RIFF' ||
      tag(8) !== 'WAVE' ||
      u32(4) + 8 !== buffer.byteLength
    )
      throw Error();
    let format, samples, size;
    for (let p = 12, count = 0; p < buffer.byteLength; ) {
      if (++count > 256) throw Error();
      const length = u32(p + 4);
      const next = p + 8 + length + (length % 2);
      if (next > buffer.byteLength) throw Error();
      if (tag(p) === 'fmt ') {
        if (format || length < 16 || u16(p + 8) !== 1 || u16(p + 22) !== 16)
          throw Error();
        format = p + 8;
      } else if (tag(p) === 'data') {
        if (samples) throw Error();
        samples = p + 8;
        size = length;
      }
      p = next;
    }
    if (!format || !samples || !size) throw Error();
    const channels = u16(format + 2);
    const rate = u32(format + 4);
    if (
      ![1, 2].includes(channels) ||
      rate < 8000 ||
      rate > 192000 ||
      size % (2 * channels) ||
      u16(format + 12) !== channels * 2 ||
      u32(format + 8) !== rate * channels * 2
    )
      throw Error();
    const frames = size / (2 * channels);
    const first = Math.floor(start * rate);
    const last =
      end === null ? frames : Math.min(frames, Math.floor(end * rate));
    if (
      !Number.isSafeInteger(first) ||
      !Number.isSafeInteger(last) ||
      first < 0 ||
      first >= last
    )
      throw Error();
    const tracks = mono ? 1 : channels;
    const length = (last - first) * tracks * 2;
    const { wav, out } = pcm(length, tracks, rate);
    let peak = 0,
      energy = 0,
      pos = 44;
    for (let frame = first; frame < last; frame++) {
      for (let ch = 0; ch < tracks; ch++) {
        const offset = samples + 2 * (frame * channels + ch);
        let value = input.getInt16(offset, true);
        if (tracks !== channels)
          value = Math.round((value + input.getInt16(offset + 2, true)) / 2);
        peak = Math.max(peak, Math.abs(value));
        energy += value * value;
        out.setInt16(pos, value, true);
        pos += 2;
      }
    }
    if (normalize && peak > 0) {
      const gain = (0.95 * 32767) / peak;
      for (let i = 44; i < pos; i += 2)
        out.setInt16(i, Math.round(out.getInt16(i, true) * gain), true);
    }
    self.postMessage(
      {
        wav,
        rate,
        tracks,
        seconds: (last - first) / rate,
        peak: peak / 32768,
        rms: Math.sqrt(energy / (length / 2)) / 32768,
      },
      [wav],
    );
  } catch {
    self.postMessage({ error: true });
  }
};

function pcm(length, tracks, rate) {
  const wav = new ArrayBuffer(44 + length);
  const out = new DataView(wav);
  const setTag = (offset, label) =>
    new Uint8Array(wav, offset, 4).set(new TextEncoder().encode(label));
  setTag(0, 'RIFF');
  out.setUint32(4, 36 + length, true);
  setTag(8, 'WAVE');
  setTag(12, 'fmt ');
  out.setUint32(16, 16, true);
  out.setUint16(20, 1, true);
  out.setUint16(22, tracks, true);
  out.setUint32(24, rate, true);
  out.setUint32(28, rate * tracks * 2, true);
  out.setUint16(32, tracks * 2, true);
  out.setUint16(34, 16, true);
  setTag(36, 'data');
  out.setUint32(40, length, true);
  return { wav, out };
}

// Convert beats to absolute frames to avoid cumulative timing drift.
function renderScore({ bpm, notes }) {
  if (
    !Number.isInteger(bpm) ||
    bpm < 50 ||
    bpm > 200 ||
    !Array.isArray(notes) ||
    notes.length < 1 ||
    notes.length > 96
  )
    throw Error();
  const rate = 44100,
    frames = (rate * 60) / bpm;
  const parts = notes.map((row) => {
    if (!Array.isArray(row) || row.length !== 4 || !row.every(Number.isFinite))
      throw Error();
    const [start, duration, key, gain] = row;
    if (
      start < 0 ||
      duration < 0.125 ||
      duration > 8 ||
      start + duration > 48 ||
      !Number.isInteger(key) ||
      key < 36 ||
      key > 96 ||
      gain <= 0 ||
      gain > 1
    )
      throw Error();
    return {
      first: Math.round(start * frames),
      end: Math.round((start + duration) * frames),
      phase: (2 * Math.PI * 440 * 2 ** ((key - 69) / 12)) / rate,
      gain,
    };
  });
  const count = Math.max(...parts.map((n) => n.end));
  const mix = new Float32Array(count);
  for (const note of parts) {
    for (let i = note.first; i < note.end; i++) {
      const tick = i - note.first,
        x = tick * note.phase;
      const envelope =
        Math.min(1, tick / 440, (note.end - i) / 2205) * Math.exp(-tick / rate);
      mix[i] +=
        note.gain *
        envelope *
        (Math.sin(x) + 0.24 * Math.sin(2 * x) + 0.08 * Math.sin(3 * x));
    }
  }
  let peak = 0;
  for (const sample of mix) peak = Math.max(peak, Math.abs(sample));
  if (!Number.isFinite(peak) || peak < 0.001) throw Error();
  const { wav, out } = pcm(count * 2, 1, rate);
  for (let i = 0; i < count; i++)
    out.setInt16(44 + i * 2, Math.round((mix[i] * 26500) / peak), true);
  self.postMessage({ wav, seconds: count / rate }, [wav]);
}

// Parse Layer III boundaries first so the decoder never receives ID3 payloads,
// unbounded samples, a second stream or an arbitrary container.
function layerThree(bytes) {
  let pos = 0,
    end = bytes.length;
  const tag = (at, name) =>
    [...name].every((ch, i) => bytes[at + i] === ch.charCodeAt(0));
  if (tag(0, 'ID3')) {
    if (bytes.length < 10 || ![2, 3, 4].includes(bytes[3])) throw Error();
    let size = 0;
    for (let i = 6; i < 10; i++) {
      if (bytes[i] > 127) throw Error();
      size = size * 128 + bytes[i];
    }
    if (size > 1048576) throw Error();
    pos = 10 + size + (bytes[3] === 4 && bytes[5] & 16 ? 10 : 0);
  }
  if (end >= 128 && tag(end - 128, 'TAG')) end -= 128;
  const frames = [];
  let samples = 0,
    rate = 0,
    channels = 0;
  while (pos < end) {
    const b = bytes[pos + 1],
      c = bytes[pos + 2],
      d = bytes[pos + 3];
    const version = (b >> 3) & 3,
      frequency = (c >> 2) & 3,
      bitrate = c >> 4;
    if (
      pos + 4 > end ||
      bytes[pos] !== 255 ||
      (b & 224) !== 224 ||
      version === 1 ||
      ((b >> 1) & 3) !== 1 ||
      frequency === 3 ||
      !bitrate ||
      bitrate === 15 ||
      (d & 3) === 2
    )
      throw Error();
    const full = version === 3;
    const hz =
      [44100, 48000, 32000][frequency] / (full ? 1 : version === 2 ? 2 : 4);
    const count = d >> 6 === 3 ? 1 : 2;
    if (rate && (hz !== rate || count !== channels)) throw Error();
    rate = hz;
    channels = count;
    const kbps = (
      full
        ? [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
        : [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
    )[bitrate];
    const length =
      Math.floor(((full ? 144000 : 72000) * kbps) / hz) + ((c >> 1) & 1);
    if (pos + length > end) throw Error();
    frames.push({
      timestamp: Math.round((samples * 1000000) / hz),
      data: bytes.subarray(pos, pos + length),
    });
    samples += full ? 1152 : 576;
    if (samples > 150 * hz || frames.length > 13000) throw Error();
    pos += length;
  }
  if (frames.length < 2 || pos !== end) throw Error();
  return { rate, channels, samples, frames };
}

async function decodeMp3(buffer) {
  const { rate, channels, samples, frames } = layerThree(
    new Uint8Array(buffer),
  );
  const config = { codec: 'mp3', sampleRate: rate, numberOfChannels: channels };
  if (!(await self.AudioDecoder.isConfigSupported(config)).supported)
    throw Error();
  const { wav, out } = pcm(samples * channels * 2, channels, rate);
  let written = 0,
    failed = false,
    wake;
  const signal = () => {
    if (wake) {
      wake();
      wake = undefined;
    }
  };
  const decoder = new self.AudioDecoder({
    error() {
      failed = true;
      signal();
    },
    output(block) {
      try {
        if (
          block.sampleRate !== rate ||
          block.numberOfChannels !== channels ||
          written + block.numberOfFrames > samples
        )
          throw Error();
        const plane = new Float32Array(block.numberOfFrames);
        for (let ch = 0; ch < channels; ch++) {
          block.copyTo(plane, { planeIndex: ch, format: 'f32-planar' });
          for (let i = 0; i < plane.length; i++) {
            if (!Number.isFinite(plane[i])) throw Error();
            const value = Math.max(
              -32768,
              Math.min(32767, Math.round(plane[i] * 32768)),
            );
            out.setInt16(44 + 2 * ((written + i) * channels + ch), value, true);
          }
        }
        written += block.numberOfFrames;
      } catch {
        failed = true;
        signal();
      } finally {
        block.close();
      }
    },
  });
  try {
    decoder.ondequeue = signal;
    decoder.configure(config);
    for (const frame of frames) {
      while (!failed && decoder.decodeQueueSize >= 16)
        await new Promise((resolve) => {
          wake = resolve;
        });
      if (failed) throw Error();
      decoder.decode(new self.EncodedAudioChunk({ type: 'key', ...frame }));
    }
    await decoder.flush();
    if (failed || !written || written > samples) throw Error();
    // Some codecs trim encoder delay. Never pad a missing tail with silence.
    const size = written * channels * 2;
    out.setUint32(4, 36 + size, true);
    out.setUint32(40, size, true);
    return written === samples ? wav : wav.slice(0, 44 + size);
  } finally {
    if (decoder.state !== 'closed') decoder.close();
  }
}
