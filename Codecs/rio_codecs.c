// Rave It Out Studio — small C bridge over libvorbis/libogg and LAME.
#include "rio_codecs.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <vorbis/codec.h>
#include <vorbis/vorbisenc.h>
#include <vorbis/vorbisfile.h>
#include "lame.h"

// ---------- Ogg Vorbis decode ----------

void *rio_ogg_open(const char *path, int *channels, long *rate, int64_t *frames) {
    OggVorbis_File *vf = calloc(1, sizeof(OggVorbis_File));
    if (!vf) return NULL;
    if (ov_fopen(path, vf) != 0) { free(vf); return NULL; }
    vorbis_info *vi = ov_info(vf, -1);
    if (!vi) { ov_clear(vf); free(vf); return NULL; }
    *channels = vi->channels;
    *rate = vi->rate;
    ogg_int64_t total = ov_pcm_total(vf, -1);
    *frames = total < 0 ? 0 : (int64_t)total;
    return vf;
}

long rio_ogg_read(void *handle, float *interleaved, long maxFrames) {
    OggVorbis_File *vf = handle;
    vorbis_info *vi = ov_info(vf, -1);
    int ch = vi->channels;
    long done = 0;
    while (done < maxFrames) {
        float **pcm = NULL;
        int section = 0;
        long got = ov_read_float(vf, &pcm, (int)(maxFrames - done), &section);
        if (got == OV_HOLE) continue;
        if (got < 0) return done > 0 ? done : got;
        if (got == 0) break;
        for (long i = 0; i < got; i++)
            for (int c = 0; c < ch; c++)
                interleaved[(done + i) * ch + c] = pcm[c][i];
        done += got;
    }
    return done;
}

void rio_ogg_close(void *handle) {
    if (!handle) return;
    ov_clear(handle);
    free(handle);
}

// ---------- Ogg Vorbis encode ----------

static int write_pages(FILE *f, ogg_stream_state *os, int flush) {
    ogg_page og;
    while (flush ? ogg_stream_flush(os, &og) : ogg_stream_pageout(os, &og)) {
        if (fwrite(og.header, 1, og.header_len, f) != (size_t)og.header_len) return -1;
        if (fwrite(og.body, 1, og.body_len, f) != (size_t)og.body_len) return -1;
    }
    return 0;
}

int rio_ogg_encode(const char *path, const float *const *planar, int channels, long rate,
                   int64_t frames, float quality, const char *title, const char *artist) {
    FILE *f = fopen(path, "wb");
    if (!f) return -1;
    vorbis_info vi; vorbis_comment vc; vorbis_dsp_state vd; vorbis_block vb;
    ogg_stream_state os; ogg_packet op;
    vorbis_info_init(&vi);
    if (vorbis_encode_init_vbr(&vi, channels, rate, quality) != 0) {
        vorbis_info_clear(&vi); fclose(f); return -2;
    }
    vorbis_comment_init(&vc);
    vorbis_comment_add_tag(&vc, "ENCODER", "Rave It Out Studio");
    if (title && *title) vorbis_comment_add_tag(&vc, "TITLE", title);
    if (artist && *artist) vorbis_comment_add_tag(&vc, "ARTIST", artist);
    vorbis_analysis_init(&vd, &vi);
    vorbis_block_init(&vd, &vb);
    srand((unsigned)time(NULL));
    ogg_stream_init(&os, rand());
    ogg_packet h, hc, hcode;
    vorbis_analysis_headerout(&vd, &vc, &h, &hc, &hcode);
    ogg_stream_packetin(&os, &h);
    ogg_stream_packetin(&os, &hc);
    ogg_stream_packetin(&os, &hcode);
    int rc = write_pages(f, &os, 1);

    const long chunk = 4096;
    int64_t pos = 0;
    int eos = 0;
    while (!eos && rc == 0) {
        long n = (long)((frames - pos) < chunk ? (frames - pos) : chunk);
        if (n <= 0) {
            vorbis_analysis_wrote(&vd, 0);
        } else {
            float **buf = vorbis_analysis_buffer(&vd, (int)n);
            for (int c = 0; c < channels; c++)
                memcpy(buf[c], planar[c] + pos, sizeof(float) * n);
            vorbis_analysis_wrote(&vd, (int)n);
            pos += n;
        }
        while (vorbis_analysis_blockout(&vd, &vb) == 1) {
            vorbis_analysis(&vb, NULL);
            vorbis_bitrate_addblock(&vb);
            while (vorbis_bitrate_flushpacket(&vd, &op)) {
                ogg_stream_packetin(&os, &op);
                if (write_pages(f, &os, 0) != 0) { rc = -3; break; }
                if (op.e_o_s) eos = 1;
            }
        }
        if (n <= 0) { write_pages(f, &os, 1); eos = 1; }
    }
    ogg_stream_clear(&os);
    vorbis_block_clear(&vb);
    vorbis_dsp_clear(&vd);
    vorbis_comment_clear(&vc);
    vorbis_info_clear(&vi);
    if (fclose(f) != 0 && rc == 0) rc = -4;
    return rc;
}

// ---------- MP3 encode ----------

int rio_mp3_encode(const char *path, const float *const *planar, int channels, long rate,
                   int64_t frames, int bitrateKbps, int vbrQuality,
                   const char *title, const char *artist) {
    if (channels < 1 || channels > 2) return -1;
    lame_t gf = lame_init();
    if (!gf) return -2;
    lame_set_num_channels(gf, channels);
    lame_set_in_samplerate(gf, (int)rate);
    lame_set_mode(gf, channels == 1 ? MONO : JOINT_STEREO);
    lame_set_quality(gf, 2);
    if (bitrateKbps > 0) {
        lame_set_VBR(gf, vbr_off);
        lame_set_brate(gf, bitrateKbps);
    } else {
        lame_set_VBR(gf, vbr_default);
        lame_set_VBR_quality(gf, (float)vbrQuality);
    }
    lame_set_write_id3tag_automatic(gf, 1);
    id3tag_init(gf);
    id3tag_add_v2(gf);
    if (title && *title) id3tag_set_title(gf, title);
    if (artist && *artist) id3tag_set_artist(gf, artist);
    id3tag_set_comment(gf, "Rave It Out Studio");
    if (lame_init_params(gf) < 0) { lame_close(gf); return -3; }

    FILE *f = fopen(path, "wb");
    if (!f) { lame_close(gf); return -4; }
    const int chunk = 8192;
    int outCap = (int)(1.25 * chunk + 7200);
    unsigned char *out = malloc(outCap);
    int rc = 0;
    for (int64_t pos = 0; pos < frames && rc == 0; pos += chunk) {
        int n = (int)((frames - pos) < chunk ? (frames - pos) : chunk);
        const float *l = planar[0] + pos;
        const float *r = channels == 2 ? planar[1] + pos : l;
        int bytes = lame_encode_buffer_ieee_float(gf, l, r, n, out, outCap);
        if (bytes < 0) { rc = -5; break; }
        if (bytes > 0 && fwrite(out, 1, bytes, f) != (size_t)bytes) rc = -6;
    }
    if (rc == 0) {
        int bytes = lame_encode_flush(gf, out, outCap);
        if (bytes > 0) fwrite(out, 1, bytes, f);
        // Write the Xing/LAME VBR header so players show the right length.
        size_t tagSize = lame_get_lametag_frame(gf, out, outCap);
        if (tagSize > 0 && tagSize <= (size_t)outCap) {
            size_t id3v2 = lame_get_id3v2_tag(gf, NULL, 0);
            fseek(f, (long)id3v2, SEEK_SET);
            fwrite(out, 1, tagSize, f);
        }
    }
    free(out);
    lame_close(gf);
    if (fclose(f) != 0 && rc == 0) rc = -7;
    return rc;
}
