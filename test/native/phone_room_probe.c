// The decrypted packet expires before a NativeCallable.listener runs.
// Pass only a checked RTP stream, sequence and length as a copied scalar.
#include <stddef.h>
#include <stdint.h>

typedef void (*Report)(void *, const uint8_t *, size_t);

void room_receive(void *context, const uint8_t *packet, size_t length) {
    size_t value = 0;
    if (length >= 12 && length < 4096 && packet[0] == 0x80 &&
        packet[8] == 0 && packet[9] == 0 && packet[10] == 0) {
        size_t stream = packet[11];
        size_t seq = ((size_t)packet[2] << 8) | packet[3];
        if (stream >= 1 && stream <= 6 &&
            packet[1] == (stream <= 3 ? 111 : 0xe0)) {
            value = (stream << 28) | (seq << 12) | length;
        }
    }
    ((Report)context)(NULL, NULL, value);
}
