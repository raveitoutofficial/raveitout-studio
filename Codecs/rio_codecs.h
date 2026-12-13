// Rave It Out Studio — small C bridge over libvorbis/libogg and LAME.
#ifndef RIO_CODECS_H
#define RIO_CODECS_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

/// Opens an Ogg Vorbis file for decoding. Returns NULL on failure.
void *rio_ogg_open(const char *path, int *channels, long *rate, int64_t *frames);
/// Reads up to maxFrames interleaved float frames. Returns frames read, 0 at end, <0 on error.
long rio_ogg_read(void *handle, float *interleaved, long maxFrames);
void rio_ogg_close(void *handle);

/// Encodes planar float audio to Ogg Vorbis. quality: -0.1 ... 1.0. Returns 0 on success.
int rio_ogg_encode(const char *path, const float *const *planar, int channels, long rate,
                   int64_t frames, float quality, const char *title, const char *artist);

/// Encodes planar float audio (1 or 2 channels) to MP3.
/// bitrateKbps > 0 selects CBR; otherwise VBR with vbrQuality 0 (best) ... 9.
int rio_mp3_encode(const char *path, const float *const *planar, int channels, long rate,
                   int64_t frames, int bitrateKbps, int vbrQuality,
                   const char *title, const char *artist);

#ifdef __cplusplus
}
#endif
#endif
