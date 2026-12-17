// Convert the device rate to 24 kHz. Integrate over each output sample interval, including fractions of
// the samples on its edges. Integer ticks carry across render quanta.
const RATE = 24000;
const FRAME_SAMPLES = 1920;

class PhoneMic extends AudioWorkletProcessor {
  remaining = sampleRate;
  sum = 0;
  count = 0;
  peak = 0;
  frame = new DataView(new ArrayBuffer(FRAME_SAMPLES * 2));

  process(inputs) {
    const input = inputs[0][0];
    if (!input) return true;
    for (let i = 0; i < input.length; i++) {
      let ticks = RATE;
      while (ticks > 0) {
        const used = Math.min(ticks, this.remaining);
        this.sum += input[i] * used;
        ticks -= used;
        this.remaining -= used;
        if (this.remaining > 0) continue;

        const value = Math.max(-1, Math.min(1, this.sum / sampleRate));
        this.remaining = sampleRate;
        this.sum = 0;
        this.peak = Math.max(this.peak, Math.abs(value));
        this.frame.setInt16(this.count * 2, Math.min(32767, Math.round(value * 32768)), true);
        if (++this.count === FRAME_SAMPLES) {
          const pcm = this.frame.buffer;
          this.port.postMessage({ pcm, peak: this.peak, time: currentTime }, [pcm]);
          this.frame = new DataView(new ArrayBuffer(FRAME_SAMPLES * 2));
          this.count = this.peak = 0;
        }
      }
    }
    // Leave the output silent. Never play phone input on phone speakers.
    return true;
  }
}

registerProcessor("phone-mic", PhoneMic);
