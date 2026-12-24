#include "gsd_render.h"
#include <stdlib.h>
#include <string.h>
#include <math.h>

gsd_engine *gsd_engine_create(double sampleRate) {
    gsd_engine *e = calloc(1, sizeof(gsd_engine));
    if (!e) return NULL;
    e->sampleRate = sampleRate > 0 ? sampleRate : 48000;
    e->testOutput = -1;
    return e;
}

void gsd_engine_destroy(gsd_engine *e) {
    if (!e) return;
    for (int i = 0; i < GSD_MAX_OUTPUTS; i++) free(e->outputs[i].delayBuffer);
    free(e);
}

void gsd_output_alloc_delay(gsd_engine *e, int index, double seconds) {
    if (index < 0 || index >= GSD_MAX_OUTPUTS) return;
    gsd_output *o = &e->outputs[index];
    free(o->delayBuffer);
    o->capacity = (int32_t)(seconds * e->sampleRate) + GSD_MAX_FRAMES + 1;
    o->delayBuffer = calloc((size_t)o->capacity * 2, sizeof(float));
    o->writePos = 0;
    // Second-order Butterworth low-pass for the subwoofer role.
    double w = 2.0 * M_PI * GSD_SUB_HZ / e->sampleRate, cw = cos(w), alpha = sin(w) / (2.0 * M_SQRT1_2);
    double a0 = 1.0 + alpha;
    o->sub.b0 = (float)((1.0 - cw) / 2.0 / a0);
    o->sub.b1 = (float)((1.0 - cw) / a0);
    o->sub.b2 = o->sub.b0;
    o->sub.a1 = (float)(-2.0 * cw / a0);
    o->sub.a2 = (float)((1.0 - alpha) / a0);
    o->subZ[0] = o->subZ[1] = 0;
}

/// Makes the signal a speaker plays for its role, on both of its channels.
static void apply_role(gsd_output *out, float *l, float *r, uint32_t n) {
    switch (out->role) {
        case 1: case 4: memcpy(r, l, n * sizeof(float)); break;            // left side
        case 2: case 5: memcpy(l, r, n * sizeof(float)); break;            // right side
        case 3: for (uint32_t i = 0; i < n; i++) { float m = 0.5f * (l[i] + r[i]); l[i] = m; r[i] = m; } break;
        case 6: {
            gsd_coefs c = out->sub;
            float z1 = out->subZ[0], z2 = out->subZ[1];
            for (uint32_t i = 0; i < n; i++) {
                float in = 0.5f * (l[i] + r[i]);
                float y = c.b0 * in + z1;
                z1 = c.b1 * in - c.a1 * y + z2;
                z2 = c.b2 * in - c.a2 * y;
                l[i] = y; r[i] = y;
            }
            if (!isfinite(z1) || fabsf(z1) < 1e-25f) z1 = 0;
            if (!isfinite(z2) || fabsf(z2) < 1e-25f) z2 = 0;
            out->subZ[0] = z1; out->subZ[1] = z2;
            break;
        }
        default: break;
    }
}

void gsd_stage_set_biquads(gsd_stage *s, const gsd_coefs *coefs, int count, float preamp) {
    if (count > GSD_MAX_BANDS) count = GSD_MAX_BANDS;
    int next = s->live ? 0 : 1;
    memcpy(s->coefs[next], coefs, sizeof(gsd_coefs) * (size_t)count);
    s->bandCount[next] = count;
    s->preamp[next] = preamp;
    __atomic_store_n(&s->live, next, __ATOMIC_RELEASE);
}

void gsd_stage_process_biquads(gsd_stage *s, float *l, float *r, uint32_t frames) {
    int set = __atomic_load_n(&s->live, __ATOMIC_ACQUIRE);
    int n = s->bandCount[set];
    float pre = s->preamp[set];
    if (pre != 1.0f) for (uint32_t i = 0; i < frames; i++) { l[i] *= pre; r[i] *= pre; }
    for (int b = 0; b < n; b++) {
        gsd_coefs c = s->coefs[set][b];
        for (int ch = 0; ch < 2; ch++) {
            float *x = ch ? r : l;
            float z1 = s->z[b][ch][0], z2 = s->z[b][ch][1];
            for (uint32_t i = 0; i < frames; i++) {
                float in = x[i];
                float out = c.b0 * in + z1;
                z1 = c.b1 * in - c.a1 * out + z2;
                z2 = c.b2 * in - c.a2 * out;
                x[i] = out;
            }
            // Flush denormals and recover from a blown-up filter.
            if (!isfinite(z1) || fabsf(z1) < 1e-25f) z1 = 0;
            if (!isfinite(z2) || fabsf(z2) < 1e-25f) z2 = 0;
            s->z[b][ch][0] = z1; s->z[b][ch][1] = z2;
        }
    }
}

static void balance(float *l, float *r, uint32_t n, float b) {
    if (b == 0) return;
    float gl = b > 0 ? 1.0f - b : 1.0f, gr = b < 0 ? 1.0f + b : 1.0f;
    for (uint32_t i = 0; i < n; i++) { l[i] *= gl; r[i] *= gr; }
}

static OSStatus au_input(void *ref, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts,
                         UInt32 bus, UInt32 frames, AudioBufferList *io) {
    gsd_engine *e = ref;
    (void)flags; (void)ts; (void)bus;
    if (io->mNumberBuffers >= 2) {
        memcpy(io->mBuffers[0].mData, e->auInL, frames * sizeof(float));
        memcpy(io->mBuffers[1].mData, e->auInR, frames * sizeof(float));
    }
    return noErr;
}

static void run_au(gsd_engine *e, gsd_stage *s, float *l, float *r, uint32_t frames) {
    if (!s->unit) return;
    // The unit's render callback reads from auInL/R; it renders into l/r in place via a two-buffer list.
    static float inL[GSD_MAX_FRAMES], inR[GSD_MAX_FRAMES];
    memcpy(inL, l, frames * sizeof(float));
    memcpy(inR, r, frames * sizeof(float));
    e->auInL = inL; e->auInR = inR;
    AURenderCallbackStruct cb = { au_input, e };
    AudioUnitSetProperty(s->unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, sizeof(cb));
    struct { AudioBufferList list; AudioBuffer second; } abl;
    abl.list.mNumberBuffers = 2;
    abl.list.mBuffers[0] = (AudioBuffer){ 1, frames * sizeof(float), l };
    abl.list.mBuffers[1] = (AudioBuffer){ 1, frames * sizeof(float), r };
    AudioTimeStamp ts = { 0 };
    ts.mFlags = kAudioTimeStampSampleTimeValid;
    ts.mSampleTime = s->sampleTime;
    AudioUnitRenderActionFlags flags = 0;
    if (AudioUnitRender(s->unit, &flags, &ts, 0, frames, &abl.list) != noErr) {
        memcpy(l, inL, frames * sizeof(float));
        memcpy(r, inR, frames * sizeof(float));
    }
    s->sampleTime += frames;
}

void gsd_chain_process(gsd_engine *e, gsd_chain *c, float *l, float *r, uint32_t frames) {
    int n = c->count;
    for (int i = 0; i < n && i < GSD_MAX_STAGES; i++) {
        gsd_stage *s = &c->stages[i];
        if (s->bypass) continue;
        switch (s->kind) {
            case GSD_STAGE_BIQUADS: gsd_stage_process_biquads(s, l, r, frames); break;
            case GSD_STAGE_BALANCE: balance(l, r, frames, s->balance); break;
            case GSD_STAGE_AU: run_au(e, s, l, r, frames); break;
            default: break;
        }
    }
}

static inline float read_place(const AudioBufferList *list, gsd_place p, uint32_t i) {
    if (p.buffer < 0 || (uint32_t)p.buffer >= list->mNumberBuffers) return 0;
    const AudioBuffer *b = &list->mBuffers[p.buffer];
    uint32_t idx = (uint32_t)p.offset + i * (uint32_t)p.stride;
    if ((idx + 1) * sizeof(float) > b->mDataByteSize || !b->mData) return 0;
    return ((const float *)b->mData)[idx];
}

static inline void write_place(AudioBufferList *list, gsd_place p, uint32_t i, float v) {
    if (p.buffer < 0 || (uint32_t)p.buffer >= list->mNumberBuffers) return;
    AudioBuffer *b = &list->mBuffers[p.buffer];
    uint32_t idx = (uint32_t)p.offset + i * (uint32_t)p.stride;
    if ((idx + 1) * sizeof(float) > b->mDataByteSize || !b->mData) return;
    ((float *)b->mData)[idx] = v;
}

static inline float soft_limit(float x) {
    const float knee = 0.89f;
    float a = fabsf(x);
    if (a <= knee) return x;
    float y = knee + (1.0f - knee) * tanhf((a - knee) / (1.0f - knee));
    return x < 0 ? -y : y;
}

static inline float meter(float old, const float *x, uint32_t n) {
    float p = 0;
    for (uint32_t i = 0; i < n; i++) { float a = fabsf(x[i]); if (a > p) p = a; }
    float decayed = old * 0.85f;
    return p > decayed ? p : decayed;
}

/// Gain ramp across one buffer, so volume moves never click.
static inline void ramp(float *l, float *r, uint32_t n, float *current, float target) {
    float c = *current;
    if (fabsf(c - target) < 1e-5f) {
        if (c != 1.0f) for (uint32_t i = 0; i < n; i++) { l[i] *= c; r[i] *= c; }
        *current = target;
        return;
    }
    float step = (target - c) / (float)n;
    for (uint32_t i = 0; i < n; i++) { c += step; l[i] *= c; r[i] *= c; }
    *current = target;
}

void gsd_engine_render(gsd_engine *e, const AudioBufferList *input, AudioBufferList *output, uint32_t frames) {
    // Silence everything first, so channels the engine doesn't use stay quiet.
    for (uint32_t b = 0; b < output->mNumberBuffers; b++)
        if (output->mBuffers[b].mData) memset(output->mBuffers[b].mData, 0, output->mBuffers[b].mDataByteSize);
    if (frames > GSD_MAX_FRAMES) frames = GSD_MAX_FRAMES;
    e->renders++;
    if (e->inputsNeeded > 0 && (!input || (int32_t)input->mNumberBuffers < e->inputsNeeded)) e->starved++;
    int outs = e->outputCount < GSD_MAX_OUTPUTS ? e->outputCount : GSD_MAX_OUTPUTS;
    for (int o = 0; o < outs; o++) {
        memset(e->busL[o], 0, frames * sizeof(float));
        memset(e->busR[o], 0, frames * sizeof(float));
    }

    int srcs = e->sourceCount < GSD_MAX_SOURCES ? e->sourceCount : GSD_MAX_SOURCES;
    for (int s = 0; s < srcs; s++) {
        gsd_source *src = &e->sources[s];
        if (!src->active || !input) continue;
        for (uint32_t i = 0; i < frames; i++) {
            e->tmpL[i] = read_place(input, src->left, i);
            e->tmpR[i] = read_place(input, src->right, i);
        }
        gsd_chain_process(e, &src->fx, e->tmpL, e->tmpR, frames);
        ramp(e->tmpL, e->tmpR, frames, &src->current, src->muted ? 0.0f : src->gain);
        if (src->limit) for (uint32_t i = 0; i < frames; i++) { e->tmpL[i] = soft_limit(e->tmpL[i]); e->tmpR[i] = soft_limit(e->tmpR[i]); }
        src->peakL = meter(src->peakL, e->tmpL, frames);
        src->peakR = meter(src->peakR, e->tmpR, frames);
        uint64_t routes = src->routes;
        for (int o = 0; o < outs; o++) {
            if (!(routes & (1ull << o))) continue;
            float *bl = e->busL[o], *br = e->busR[o];
            for (uint32_t i = 0; i < frames; i++) { bl[i] += e->tmpL[i]; br[i] += e->tmpR[i]; }
        }
    }

    for (int o = 0; o < outs; o++) {
        gsd_output *out = &e->outputs[o];
        if (!out->active) continue;
        float *l = e->busL[o], *r = e->busR[o];
        gsd_chain_process(e, &out->fx, l, r, frames);
        balance(l, r, frames, out->balance);
        ramp(l, r, frames, &out->current, out->muted ? 0.0f : out->gain);
        for (uint32_t i = 0; i < frames; i++) { l[i] = soft_limit(l[i]); r[i] = soft_limit(r[i]); }
        apply_role(out, l, r, frames);
        if (out->swap) { float *t = l; l = r; r = t; }
        // Delay line: write now, read `delayFrames` back.
        if (out->delayBuffer && out->capacity > 0) {
            int32_t cap = out->capacity, d = out->delayFrames;
            if (d < 0) d = 0;
            if (d > cap - (int32_t)frames - 1) d = cap - (int32_t)frames - 1;
            float *buf = out->delayBuffer;
            int32_t w = out->writePos;
            for (uint32_t i = 0; i < frames; i++) {
                buf[2 * w] = l[i]; buf[2 * w + 1] = r[i];
                int32_t rd = w - d; if (rd < 0) rd += cap;
                l[i] = buf[2 * rd]; r[i] = buf[2 * rd + 1];
                if (++w >= cap) w = 0;
            }
            out->writePos = w;
        }
        // Channel test: a quiet tone instead of the sound, on the chosen side (swapped like the sound is).
        if (o == e->testOutput) {
            int side = e->testSide;
            if (out->swap && side != 3) side = side == 1 ? 2 : 1;
            double step = 2.0 * M_PI * GSD_TEST_HZ / e->sampleRate;
            float env = e->testEnvelope;
            for (uint32_t i = 0; i < frames; i++) {
                if (env < 1.0f) env += 1.0f / 480.0f;    // ~10 ms fade-in, no click
                float v = GSD_TEST_LEVEL * (env < 1.0f ? env : 1.0f) * (float)sin(e->testPhase);
                e->testPhase += step;
                if (e->testPhase > 2.0 * M_PI) e->testPhase -= 2.0 * M_PI;
                l[i] = (side & 1) ? v : 0;
                r[i] = (side & 2) ? v : 0;
            }
            e->testEnvelope = env;
        }
        out->peakL = meter(out->peakL, l, frames);
        out->peakR = meter(out->peakR, r, frames);
        for (uint32_t i = 0; i < frames; i++) {
            write_place(output, out->left, i, l[i]);
            write_place(output, out->right, i, r[i]);
        }
    }
}
