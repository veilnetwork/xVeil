// Test-only. Encode a distinct tone and luma pattern for each direction.
// Decode before returning from the native callback while the packet is valid.
#include <math.h>
#include <opus.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <vpx/vp8cx.h>
#include <vpx/vp8dx.h>
#include <vpx/vpx_decoder.h>

enum { width = 64, height = 48, samples = 960, capacity = 1000 };

static double phase(int side, int i) {
    return 2 * M_PI * (600 * (side + 1)) * i / 48000;
}

static int encode_audio(uint8_t *out, int side) {
    int error;
    OpusEncoder *encoder = opus_encoder_create(48000, 1, OPUS_APPLICATION_AUDIO, &error);
    if (!encoder) return 0;
    opus_int16 pcm[samples];
    for (int i = 0; i < samples; i++)
        pcm[i] = (opus_int16)(12000 * sin(phase(side, i)));
    int size = opus_encode(encoder, pcm, samples, out, capacity);
    opus_encoder_destroy(encoder);
    return size;
}

static int decode_audio(const uint8_t *data, size_t size) {
    int error;
    OpusDecoder *decoder = opus_decoder_create(48000, 1, &error);
    if (!decoder) return 0;
    opus_int16 pcm[samples];
    int count = opus_decode(decoder, data, (opus_int32)size, pcm, samples, 0);
    opus_decoder_destroy(decoder);
    if (count != samples) return 0;
    // Ignore encoder lookahead. Distinguish the two tones by correlation.
    double peaks[3] = {0};
    for (int side = 0; side < 3; side++) {
        double x = 0, y = 0;
        for (int i = 480; i < samples; i++) {
            x += pcm[i] * sin(phase(side, i));
            y += pcm[i] * cos(phase(side, i));
        }
        peaks[side] = hypot(x, y);
    }
    int side = peaks[1] > peaks[0];
    if (peaks[2] > peaks[side]) side = 2;
    if (peaks[side] < 500000) return 0;
    for (int i = 0; i < 3; i++)
        if (i != side && peaks[side] <= 5 * peaks[i]) return 0;
    return 1 + side;
}

static int encode_video(uint8_t *out, int side) {
    vpx_codec_ctx_t encoder;
    vpx_codec_enc_cfg_t cfg;
    vpx_codec_iface_t *codec = vpx_codec_vp8_cx();
    if (vpx_codec_enc_config_default(codec, &cfg, 0)) return 0;
    cfg.g_w = width;
    cfg.g_h = height;
    cfg.g_lag_in_frames = 0;
    if (vpx_codec_enc_init(&encoder, codec, &cfg, 0)) return 0;
    uint8_t yuv[width * height * 3 / 2];
    memset(yuv, 128, sizeof(yuv));
    memset(yuv, 40 + side * 80, width * height / 2);
    memset(yuv + width * height / 2, 200 - side * 80, width * height / 2);
    vpx_image_t frame;
    int size = 0;
    if (vpx_img_wrap(&frame, VPX_IMG_FMT_I420, width, height, 1, yuv) &&
        !vpx_codec_encode(&encoder, &frame, 0, 1, VPX_EFLAG_FORCE_KF, VPX_DL_REALTIME)) {
        vpx_codec_iter_t iter = NULL;
        const vpx_codec_cx_pkt_t *pkt;
        while ((pkt = vpx_codec_get_cx_data(&encoder, &iter))) {
            if (pkt->kind == VPX_CODEC_CX_FRAME_PKT && pkt->data.frame.sz <= capacity) {
                size = (int)pkt->data.frame.sz;
                memcpy(out, pkt->data.frame.buf, size);
                break;
            }
        }
    }
    vpx_codec_destroy(&encoder);
    return size;
}

static int decode_video(const uint8_t *data, size_t size) {
    vpx_codec_ctx_t decoder;
    if (vpx_codec_dec_init(&decoder, vpx_codec_vp8_dx(), NULL, 0)) return 0;
    int result = 0;
    if (!vpx_codec_decode(&decoder, data, (unsigned int)size, NULL, 0)) {
        vpx_codec_iter_t iter = NULL;
        vpx_image_t *img = vpx_codec_get_frame(&decoder, &iter);
        if (img && img->d_w == width && img->d_h == height) {
            int side = img->planes[0][0] / 80;
            result = side < 3 ? 4 + side : 0;
            for (int y = 0; y < height; y++) {
                int expected = y < height / 2 ? 40 + side * 80 : 200 - side * 80;
                for (int x = 0; x < width; x++) {
                    if (abs(img->planes[0][y * img->stride[0] + x] - expected) > 10)
                        result = 0;
                }
            }
        }
    }
    vpx_codec_destroy(&decoder);
    return result;
}

// 12-byte RTP header plus optional one-byte VP8 payload descriptor.
int fixture_payload(uint8_t *out, int video, int side) {
    if (!video) return encode_audio(out, side);
    out[0] = 0x10;
    int size = encode_video(out + 1, side);
    return size ? size + 1 : 0;
}

typedef void (*Report)(void *, const uint8_t *, size_t);
void fixture_receive(void *context, const uint8_t *packet, size_t len) {
    int result = 0;
    // Only fixture SSRCs with prefix 0x58 carry encoded frames.
    if (len > 12 && len <= capacity + 13 && packet[0] == 0x80 && packet[8] == 0x58) {
        if (packet[1] == 111)
            result = decode_audio(packet + 12, len - 12);
        if (packet[1] == 0xe0 && len > 13 && packet[12] == 0x10)
            result = decode_video(packet + 13, len - 13);
    }
    // Copy the sequence number into the scalar callback argument. Dart
    // receives this asynchronously after the native packet has expired.
    size_t value = result ? ((size_t)packet[2] << 8) | packet[3] : len;
    ((Report)context)((void *)(uintptr_t)result, NULL, value);
}
