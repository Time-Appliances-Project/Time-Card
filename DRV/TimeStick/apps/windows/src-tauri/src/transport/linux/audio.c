#include <pulse/simple.h>
#include <pulse/error.h>
#include <stdint.h>
#include <stddef.h>

static pa_simple *open_output(int *error) {
    const pa_sample_spec spec = { PA_SAMPLE_S16LE, 48000, 1 };
    const pa_buffer_attr buffer = { .maxlength = 48000, .tlength = 1920,
        .prebuf = 0, .minreq = 480, .fragsize = (uint32_t)-1 };
    return pa_simple_new(NULL, "ISPCS", PA_STREAM_PLAYBACK, NULL, "Timing pulse",
                         &spec, NULL, &buffer, error);
}
int ispcs_audio_probe(void) {
    int error = 0;
    pa_simple *stream = open_output(&error);
    if (!stream) return -1;
    pa_simple_free(stream);
    return 0;
}
int ispcs_audio_play(const uint8_t *bytes, size_t length) {
    if (!bytes || !length || length > 9600 || (length & 1)) return -1;
    int error = 0, result;
    pa_simple *stream = open_output(&error);
    if (!stream) return -1;
    result = pa_simple_write(stream, bytes, length, &error);
    if (!result) result = pa_simple_drain(stream, &error);
    pa_simple_free(stream);
    return result;
}
