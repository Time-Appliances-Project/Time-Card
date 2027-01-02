#include <time.h>
#include <sys/ioctl.h>
#include <sound/asound.h>

int ispcs_midi_prepare(int fd) {
    struct snd_rawmidi_params p = {0};
    p.stream = SNDRV_RAWMIDI_STREAM_OUTPUT;
    p.buffer_size = 4096;
    p.avail_min = 1;
    p.no_active_sensing = 1;
    return ioctl(fd, SNDRV_RAWMIDI_IOCTL_PARAMS, &p);
}
int ispcs_midi_output_empty(int fd) {
    struct snd_rawmidi_status s = {0};
    s.stream = SNDRV_RAWMIDI_STREAM_OUTPUT;
    if (ioctl(fd, SNDRV_RAWMIDI_IOCTL_STATUS, &s) < 0) return -1;
    return s.avail >= 4096;
}
void ispcs_midi_drop(int fd) {
    int stream = SNDRV_RAWMIDI_STREAM_OUTPUT;
    (void)ioctl(fd, SNDRV_RAWMIDI_IOCTL_DROP, &stream);
}
