// Real-time mixing for Grabwell Sound & Display.
//
// The engine reads sound captured from apps (taps) and writes it to one or more speakers. Everything here runs on the
// audio thread: no allocation, no locks. The main thread changes parameters by writing single 32-bit fields
// (atomic on arm64/x86-64) and swaps filter coefficient sets with a version flag. Structural changes (adding a
// source or a speaker) happen only while the engine is stopped.

#ifndef GSD_RENDER_H
#define GSD_RENDER_H

#include <stdint.h>
#include <AudioToolbox/AudioToolbox.h>

#define GSD_MAX_SOURCES 48
#define GSD_MAX_OUTPUTS 12
#define GSD_MAX_STAGES 10
#define GSD_MAX_BANDS 40
#define GSD_MAX_FRAMES 8192
#define GSD_SUB_HZ 120.0
#define GSD_TEST_HZ 440.0
#define GSD_TEST_LEVEL 0.1f

typedef enum { GSD_STAGE_NONE = 0, GSD_STAGE_BIQUADS = 1, GSD_STAGE_BALANCE = 2, GSD_STAGE_AU = 3 } gsd_stage_kind;

typedef struct { float b0, b1, b2, a1, a2; } gsd_coefs;

typedef struct {
    int32_t kind;          // gsd_stage_kind
    int32_t bypass;        // 1 = skip
    // Biquads: two coefficient sets; `live` says which one the audio thread reads.
    int32_t live;
    int32_t bandCount[2];
    gsd_coefs coefs[2][GSD_MAX_BANDS];
    float preamp[2];       // linear gain before the filters
    float z[GSD_MAX_BANDS][2][2]; // filter state per band, channel, (z1,z2)
    // Balance: -1 (left) … +1 (right).
    float balance;
    // Audio Unit (an effect already initialised for 2-channel non-interleaved float at the engine's rate).
    AudioUnit unit;
    double sampleTime;
} gsd_stage;

typedef struct {
    int32_t count;
    gsd_stage stages[GSD_MAX_STAGES];
} gsd_chain;

/// Where one channel lives in an AudioBufferList: buffer index, first sample offset, step between samples.
typedef struct { int32_t buffer, offset, stride; } gsd_place;

typedef struct {
    int32_t active;
    gsd_place left, right;   // in the input list (same place twice for a mono tap)
    float gain;              // target linear gain (volume × boost); ramps to it
    float current;
    int32_t muted;
    int32_t limit;           // soft limiter (used when boosted above 1×)
    uint64_t routes;         // bit i set = send to output i
    gsd_chain fx;
    float peakL, peakR;      // meters, written by the audio thread
} gsd_source;

typedef struct {
    int32_t active;
    gsd_place left, right;   // in the output list
    float gain;
    float current;
    int32_t muted;
    int32_t role;            // 0 full stereo, 1 front left, 2 front right, 3 centre, 4 left surround,
                             // 5 right surround, 6 subwoofer (B-10, B-22): roles play one signal on both channels
    int32_t swap;            // 1 = left and right change places (B-23)
    float balance;           // -1 … +1
    int32_t delayFrames;     // wanted delay, 0 … capacity-1
    float *delayBuffer;      // 2 × capacity floats, set up before starting
    int32_t capacity;
    int32_t writePos;
    gsd_chain fx;
    float peakL, peakR;
    gsd_coefs sub;           // subwoofer low-pass (set by gsd_output_alloc_delay)
    float subZ[2];
} gsd_output;

typedef struct {
    double sampleRate;
    int32_t sourceCount, outputCount;
    gsd_source sources[GSD_MAX_SOURCES];
    gsd_output outputs[GSD_MAX_OUTPUTS];
    float busL[GSD_MAX_OUTPUTS][GSD_MAX_FRAMES];
    float busR[GSD_MAX_OUTPUTS][GSD_MAX_FRAMES];
    float tmpL[GSD_MAX_FRAMES], tmpR[GSD_MAX_FRAMES];
    // Audio Unit input hand-off.
    float *auInL, *auInR;
    // Channel test (B-23): output index (-1 none) and side (1 left, 2 right, 3 both).
    int32_t testOutput, testSide;
    double testPhase;
    float testEnvelope;
    // Health (B-24), written by the audio thread: render calls, and calls where the apps' sound was missing.
    uint64_t renders, starved;
    int32_t inputsNeeded;    // input buffers the sources read (set before starting)
} gsd_engine;

gsd_engine *gsd_engine_create(double sampleRate);
void gsd_engine_destroy(gsd_engine *e);
/// Gives output `index` a delay line able to hold `seconds` (and sets up its subwoofer filter).
void gsd_output_alloc_delay(gsd_engine *e, int index, double seconds);

/// The IOProc body: mixes `input` into `output`.
void gsd_engine_render(gsd_engine *e, const AudioBufferList *input, AudioBufferList *output, uint32_t frames);

/// Main thread: writes a new set of filter coefficients and makes it live.
void gsd_stage_set_biquads(gsd_stage *s, const gsd_coefs *coefs, int count, float preamp);

/// Plain filtering of an interleaved stereo buffer by one stage's biquads (for tests and previews).
void gsd_stage_process_biquads(gsd_stage *s, float *l, float *r, uint32_t frames);

/// Runs a whole chain on two channel buffers (used by the render and by tests).
void gsd_chain_process(gsd_engine *e, gsd_chain *c, float *l, float *r, uint32_t frames);

#endif
