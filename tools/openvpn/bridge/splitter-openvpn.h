// SPDX-License-Identifier: MIT
// The only surface between the app's Swift code and OpenVPN 3 Core. Plain C: no C++ type,
// no log text and no server text crosses it, only addresses of the tunnel and fixed codes.
#ifndef SPLITTER_OPENVPN_H
#define SPLITTER_OPENVPN_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#pragma clang assume_nonnull begin

typedef struct splitter_ovpn splitter_ovpn;

// What the server assigned. A proposal: the caller decides on routes, DNS and MTU.
// All pointers are valid during the callback only.
typedef struct {
    const char *address;      // IPv4 address of this Mac in the tunnel
    int32_t prefix;           // its prefix length
    const char *server;       // address the engine is connected to, IPv4 or IPv6
    int32_t mtu;              // 0: the server named none
    const char *_Nullable const *_Nullable dns; // IPv4 only
    int32_t dns_count;
    int32_t routes;           // how many IPv4 routes the server proposed; none is applied
    int32_t default_route;    // 1: the server proposed to carry everything; not applied either
    const char *_Nullable address6; // IPv6 address of this Mac in the tunnel; NULL: none assigned
    const char *_Nullable const *_Nullable routes6; // what the server carries of IPv6, as "address/prefix"
    int32_t routes6_count;    // 0 without an address
} splitter_ovpn_network;

enum {
    SPLITTER_OVPN_RECONNECTING = 1, // the session is gone, the engine keeps trying
    SPLITTER_OVPN_ENDED = 2,        // the engine ended without a failure
    // Failures. The engine has ended.
    SPLITTER_OVPN_CONFIGURATION = 10,
    SPLITTER_OVPN_CREDENTIALS = 11,     // name or password refused, or missing
    SPLITTER_OVPN_CHALLENGE = 12,       // the server wants a one-time code or a browser login
    SPLITTER_OVPN_SERVER_IDENTITY = 13, // the server's certificate was not accepted
    SPLITTER_OVPN_CLIENT_IDENTITY = 14, // the server did not accept our certificate
    SPLITTER_OVPN_REFUSED = 15,         // the server ended the session
    SPLITTER_OVPN_KEY_PASSWORD = 16,    // the private key could not be opened
    SPLITTER_OVPN_ADDRESS = 17,         // no usable IPv4 address was assigned
    SPLITTER_OVPN_PROTOCOL = 18,        // no TLS version or cipher in common
    SPLITTER_OVPN_ENGINE = 19
};

// Called on the engine's own thread, never after splitter_ovpn_stop() has returned.
// A callback must not call splitter_ovpn_stop() or splitter_ovpn_send().
typedef struct {
    void *_Nullable context;
    // The protocol is up. Packets flow after splitter_ovpn_open() with this epoch.
    // Comes again after each reconnection, with a higher epoch.
    void (*network)(void *_Nullable context, uint64_t epoch, const splitter_ovpn_network *network);
    void (*packet)(void *_Nullable context, const uint8_t *bytes, int32_t length);
    void (*event)(void *_Nullable context, int32_t event);
    // Tests only. The product passes NULL, because this text names servers and options.
    void (*_Nullable log)(void *_Nullable context, const char *text);
} splitter_ovpn_callbacks;

// Every string is copied; the bridge wipes its copies once the core has read them.
// NULL when memory or a thread is missing. Any other failure arrives as an event.
// allow_cbc: the file itself names an AES-CBC cipher. Otherwise a server that has nothing
// newer is refused; ciphers older than AES and unencrypted sessions always are.
splitter_ovpn *_Nullable splitter_ovpn_start(const char *profile, const char *_Nullable username,
                                             const char *_Nullable password, const char *_Nullable key_password,
                                             int32_t allow_cbc, const splitter_ovpn_callbacks *callbacks);

// The system took the settings of this epoch. An older epoch is ignored.
void splitter_ovpn_open(splitter_ovpn *engine, uint64_t epoch);

// Hands over whole IP packets, laid out one after the other, and waits until the engine
// took them. Packets are dropped, like on any other link, while there is no session.
void splitter_ovpn_send(splitter_ovpn *engine, const uint8_t *bytes, const int32_t *lengths, int32_t count);

// One batch kept by its owner, copied straight into the core's packet buffers.
// copy returns a whole packet's length or zero to skip it. The destination is
// valid only during that call. Neither callback may block or stop the engine.
typedef struct {
    void *context;
    uint64_t epoch;
    int32_t count;
    int32_t (*copy)(void *context, int32_t index, uint8_t *destination, int32_t capacity);
    void (*finish)(void *context);
} splitter_ovpn_batch;

// 1: descriptor copied, finish runs exactly once on the core thread, even on
// cancellation. It may run before submit returns. 0: no callback, caller owns it.
int32_t splitter_ovpn_submit(splitter_ovpn *engine, const splitter_ovpn_batch *batch);

// The network of this Mac changed, or it woke up: new sockets and a new session.
// Also goes on after splitter_ovpn_pause().
void splitter_ovpn_reconnect(splitter_ovpn *engine);
// No usable network: stop trying until splitter_ovpn_reconnect().
void splitter_ovpn_pause(splitter_ovpn *engine);

// Ends the session, waits for the engine's thread and frees everything.
void splitter_ovpn_stop(splitter_ovpn *engine);

const char *splitter_ovpn_version(void);

#pragma clang assume_nonnull end

#ifdef __cplusplus
}
#endif
#endif
