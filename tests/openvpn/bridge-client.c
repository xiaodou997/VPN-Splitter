// SPDX-License-Identifier: MIT
// Test tool only: drives the bridge the way the extension does and prints what it reports.
// Commands on stdin: "open", "send N", "reconnect", "pause", "stop". No network interface.
#include "splitter-openvpn.h"

#include <arpa/inet.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static uint64_t epoch;
static uint8_t own[4];

static void network(void *context, uint64_t number, const splitter_ovpn_network *value) {
    (void)context;
    pthread_mutex_lock(&lock);
    epoch = number;
    inet_pton(AF_INET, value->address, own);
    pthread_mutex_unlock(&lock);
    printf("NETWORK %llu %s/%d server=%s mtu=%d routes=%d default=%d dns=", number, value->address, value->prefix,
           value->server, value->mtu, value->routes, value->default_route);
    for (int index = 0; index < value->dns_count; ++index) printf("%s%s", index ? "," : "", value->dns[index]);
    printf("\n");
}

static void packet(void *context, const uint8_t *bytes, int32_t length) {
    (void)context;
    printf("PACKET %d from=%d.%d.%d.%d\n", length, bytes[12], bytes[13], bytes[14], bytes[15]);
}

static void event(void *context, int32_t code) { (void)context; printf("EVENT %d\n", code); }
static void text(void *context, const char *line) { (void)context; fprintf(stderr, "core: %s", line); }

static char *contents(const char *path) {
    FILE *file = fopen(path, "rb");
    if (!file) return NULL;
    char *result = calloc(1, 1 << 20);
    if (result) fread(result, 1, (1 << 20) - 1, file);
    fclose(file);
    return result;
}

static void send_packets(splitter_ovpn *engine, int count, int length) {
    uint8_t *bytes = calloc((size_t)count, (size_t)length);
    int32_t *lengths = calloc((size_t)count, sizeof(int32_t));
    if (!bytes || !lengths) abort();
    for (int index = 0; index < count; ++index) {
        uint8_t *head = bytes + index * length;
        head[0] = 0x45; head[2] = (uint8_t)(length >> 8); head[3] = (uint8_t)length; head[8] = 64; head[9] = 253;
        pthread_mutex_lock(&lock);
        memcpy(head + 12, own, 4);
        pthread_mutex_unlock(&lock);
        const uint8_t target[4] = {198, 51, 100, 7};
        memcpy(head + 16, target, 4);
        lengths[index] = length;
    }
    splitter_ovpn_send(engine, bytes, lengths, count);
    free(bytes);
    free(lengths);
}

int main(int count, char **arguments) {
    if (count != 6) return 2;
    setvbuf(stdout, NULL, _IOLBF, 0);
    char *profile = contents(arguments[1]);
    if (!profile) return 2;
    const splitter_ovpn_callbacks callbacks = {NULL, network, packet, event, text};
    splitter_ovpn *engine = splitter_ovpn_start(profile, arguments[2], arguments[3], arguments[4], atoi(arguments[5]), &callbacks);
    free(profile);
    if (!engine) return 3;
    char line[64];
    while (fgets(line, sizeof line, stdin)) {
        int number = 0, length = 84;
        if (!strncmp(line, "open", 4)) {
            pthread_mutex_lock(&lock);
            const uint64_t current = epoch;
            pthread_mutex_unlock(&lock);
            splitter_ovpn_open(engine, current);
        } else if (sscanf(line, "send %d %d", &number, &length) >= 1) send_packets(engine, number, length);
        else if (!strncmp(line, "reconnect", 9)) splitter_ovpn_reconnect(engine);
        else if (!strncmp(line, "pause", 5)) splitter_ovpn_pause(engine);
        else break;
        printf("DONE %s", line);
    }
    splitter_ovpn_stop(engine);
    printf("STOPPED\n");
    return 0;
}
