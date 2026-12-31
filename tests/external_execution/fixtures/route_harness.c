/* SPDX-License-Identifier: MIT
 * Executes the actual native adapter, replacing only Darwin declarations/syscalls.
 * This is not kernel routing, administrator authentication or macOS ABI evidence.
 */
#include <assert.h>
#include <stdio.h>
#include "darwin_fixture.h"
#include "actual_external_route.c"

static struct { unsigned char bytes[512]; size_t length; int truncated; } messages[32];
static int head, tail, add_calls, delete_calls, fail_add, suppress_reply, wrong_seq, wrong_type, wrong_index;
static int inject_after_get, root = 1, sockets, closes;
static int get_calls, fault_get_index, get_fault, inject_before_add, suppress_delete;
static int radix_replies, scope_mode, drop_scope;
/* Independent dispatch metadata: not encoded in rt_msghdr or the IP payload.
 * A protocol-0 ADD echo must be filtered from an AF_INET-only subscriber. */
static int socket_protocol, filtered_messages;
static void (*notification_hook)(int type, int sequence, pid_t pid);
static uint64_t clock_ns;
static er_spec table[ER_SESSION_LIMIT]; static int table_count;
static er_spec specimen(void) { return (er_spec){0xc6336404u, 0xc0000201u, 2, 9, 32, 0}; }
static void reset(void) {
    head = tail = add_calls = delete_calls = fail_add = suppress_reply = wrong_seq = wrong_type = wrong_index = 0;
    inject_after_get = table_count = sockets = closes = 0; root = 1; clock_ns = 1000000000ull;
    get_calls = fault_get_index = get_fault = inject_before_add = suppress_delete = radix_replies = 0;
    scope_mode = drop_scope = 0;
    socket_protocol = -1; filtered_messages = 0; notification_hook = NULL;
}
int mach_timebase_info(mach_timebase_info_data_t *info) { info->numer = info->denom = 1; return 0; }
uint64_t mach_continuous_time(void) { clock_ns += 1000; return clock_ns; }
int fake_socket(int family, int type, int protocol) { assert(family == PF_ROUTE && type == SOCK_RAW && (protocol == 0 || protocol == AF_INET)); socket_protocol = protocol; sockets++; return 20; }
int fake_close(int fd) { assert(fd == 20); closes++; return 0; }
int fake_fcntl(int fd, int command, ...) { assert(fd == 20 && (command == F_SETFD || command == F_SETFL)); return 0; }
int fake_setsockopt(int fd, int level, int name, const void *value, socklen_t length) {
    assert(fd == 20 && level == SOL_SOCKET && name == SO_RCVBUF && value && length == sizeof(int)); return 0;
}
uid_t fake_getuid(void) { return root ? 0 : 501; }
uid_t fake_geteuid(void) { return fake_getuid(); }
pid_t fake_getpid(void) { return 4321; }
/* Independent synthetic response encoder. Do not round-trip the production
 * request() builder when testing a returned radix mask. This uses fixture ABI
 * declarations, not captured user bytes or a claim about the installed SDK. */
static size_t wire_span(size_t n) { return n == 0 ? 4 : ((n + 3) / 4) * 4; }
static size_t mask_offset(void) { return sizeof(struct rt_msghdr) + 2 * sizeof(struct sockaddr_in); }
static size_t mask_wire(unsigned char bytes[512], er_spec spec, int type, int sequence,
                        pid_t pid, int error, int flags, unsigned char family, int compact) {
    struct rt_msghdr h; memset(&h, 0, sizeof(h));
    h.rtm_version = RTM_VERSION; h.rtm_type = (uint8_t)type;
    h.rtm_index = spec.interface_index; h.rtm_pid = pid; h.rtm_seq = sequence; h.rtm_errno = error;
    h.rtm_addrs = RTA_DST | RTA_GATEWAY | RTA_NETMASK | RTA_IFP;
    h.rtm_flags = flags >= 0 ? flags : RTF_UP | RTF_GATEWAY | RTF_STATIC | RTF_PROTO2 |
                                     (spec.prefix == 32 ? RTF_HOST : 0);
    memset(bytes, 0, 512);
    struct sockaddr_in sa; memset(&sa, 0, sizeof(sa));
    sa.sin_len = sizeof(sa); sa.sin_family = AF_INET;
    sa.sin_addr.s_addr = htonl(spec.destination);
    size_t offset = sizeof(h);
    memcpy(bytes + offset, &sa, sizeof(sa)); offset += sizeof(sa);
    sa.sin_addr.s_addr = htonl(spec.gateway);
    memcpy(bytes + offset, &sa, sizeof(sa)); offset += sizeof(sa);
    unsigned char mask[sizeof(struct sockaddr_in)]; memset(mask, 0, sizeof(mask));
    // The three skipped bytes are opaque to the IPv4 prefix, not an address family.
    memset(mask + 1, family, offsetof(struct sockaddr_in, sin_addr) - 1);
    for (unsigned bit = 0; bit < spec.prefix; ++bit)
        mask[offsetof(struct sockaddr_in, sin_addr) + bit / 8] |= (unsigned char)(0x80u >> (bit % 8));
    size_t n = sizeof(mask);
    if (compact) {
        n = spec.prefix == 0 ? 0 : offsetof(struct sockaddr_in, sin_addr) + (spec.prefix + 7) / 8;
    }
    mask[0] = (unsigned char)n;
    memcpy(bytes + offset, mask, n);
    // Padding deliberately nonzero: decode must zero-extend logical mask bytes,
    // never interpret this padding (including sa_len=0) as prefix bits.
    memset(bytes + offset + n, 0xa5, wire_span(n) - n);
    if (n == 0) bytes[offset] = 0;
    offset += wire_span(n);
    struct sockaddr_dl link; memset(&link, 0, sizeof(link));
    link.sdl_len = sizeof(link); link.sdl_family = AF_LINK; link.sdl_index = spec.interface_index;
    memcpy(bytes + offset, &link, sizeof(link)); offset += sizeof(link);
    h.rtm_msglen = (uint16_t)offset; memcpy(bytes, &h, sizeof(h));
    return offset;
}
static void enqueue(er_spec spec, int type, int sequence, pid_t pid, int error, int flags) {
    int dispatch = type == RTM_GET || type == RTM_DELETE ? AF_INET : 0;
    if (socket_protocol && socket_protocol != dispatch) { filtered_messages++; return; }
    assert(tail < 32);
    er_context dummy; memset(&dummy, 0, sizeof(dummy)); dummy.pid = pid;
    const int scoped = spec.scoped; spec.scoped = 0; // The builder only frames this synthetic reply.
    size_t length;
    if (radix_replies) {
        length = mask_wire(messages[tail].bytes, spec, type, sequence, pid, error, flags, 0xff, 1);
    } else { assert(request(&dummy, RTM_ADD, spec, messages[tail].bytes, &length)); }
    struct rt_msghdr h; memcpy(&h, messages[tail].bytes, sizeof(h));
    h.rtm_type = (uint8_t)type; h.rtm_seq = sequence; h.rtm_pid = pid; h.rtm_errno = error;
    if (flags >= 0) h.rtm_flags = flags;
    if (scope_mode == 2 && scoped && flags < 0) h.rtm_flags |= RTF_IFSCOPE;
    if (scope_mode == 1 && spec.prefix == 32 && (spec.destination == 0x01010101u || spec.destination == 0xdf050505u || spec.destination == 0x08080808u) && type != drop_scope)
        h.rtm_flags |= RTF_IFSCOPE;
    memcpy(messages[tail].bytes, &h, sizeof(h)); messages[tail].length = length; messages[tail].truncated = 0; tail++;
}
ssize_t fake_write(int fd, const void *bytes, size_t n) {
    assert(fd == 20);
    struct er_message req; memset(&req, 0, sizeof(req));
    assert(n >= sizeof(struct rt_msghdr) + sizeof(struct sockaddr_in));
    struct rt_msghdr h; memcpy(&h, bytes, sizeof(h));
    if (h.rtm_type == RTM_GET) {
        struct sockaddr_in dst; memcpy(&dst, (const unsigned char *)bytes + sizeof(h), sizeof(dst));
        req.destination = ntohl(dst.sin_addr.s_addr);
    } else { assert(decode(bytes, n, &req)); }
    if (scope_mode == 1) {
        int readback = 0;
        for (int i = 0; i < table_count; ++i) readback |= table[i].destination == req.destination;
        if (h.rtm_type != RTM_GET || readback) {
            assert((h.rtm_flags & RTF_IFSCOPE) && h.rtm_index == 2 && (req.destination == 0x01010101u || req.destination == 0xdf050505u || req.destination == 0x08080808u));
        } else { assert(!(h.rtm_flags & RTF_IFSCOPE)); }
    }
    if (notification_hook) notification_hook(h.rtm_type, h.rtm_seq, h.rtm_pid);
    if (h.rtm_type == RTM_GET) {
        ++get_calls;
        int fault = get_calls == fault_get_index ? get_fault : 0;
        if (fault == 1 || fault == 8) {
            if (fault == 8) { errno = ENETDOWN; return -1; }
            return (ssize_t)n; // query timeout, not a mutation
        }
        er_spec s = specimen(); int found = 0;
        for (int i = 0; i < table_count; ++i) {
            // Two scopes are two keys. An ordinary lookup never returns a scoped row.
            if (scope_mode == 2 && table[i].scoped != !!(h.rtm_flags & RTF_IFSCOPE)) continue;
            if ((req.destination & prefix_mask(table[i].prefix)) == table[i].destination) { s = table[i]; found = 1; break; }
        }
        int flags = -1;
        if (!found && req.destination == s.gateway) {
            s.destination = s.gateway; s.prefix = 32; flags = RTF_UP | RTF_HOST;
        } else if (!found) {
            s.destination = req.destination & 0x80000000u; s.prefix = 1; s.interface_index = 9; flags = RTF_UP | RTF_GATEWAY;
        }
        if (fault == 9) s.interface_index = 4;
        enqueue(s, fault == 6 ? RTM_ADD : RTM_GET, h.rtm_seq + (fault == 5), h.rtm_pid, fault == 4 ? EACCES : 0, flags);
        if (fault == 2) messages[tail - 1].bytes[2] = 99;
        if (fault == 3) {
            size_t ifp = sizeof(struct rt_msghdr) + 3 * sizeof(struct sockaddr_in);
            messages[tail - 1].bytes[ifp + 1] = AF_INET;
        }
        if (fault == 7) messages[tail - 1].truncated = 1;
        if (fault == 10) {
            unsigned char *mask = messages[tail - 1].bytes + mask_offset();
            mask[offsetof(struct sockaddr_in, sin_addr)] = 0xa0; // non-contiguous /1 or /32
        }
        if (inject_before_add && get_calls == 2) enqueue(s, 99, 0, 777, 0, flags);
        if (fault == 4) { errno = EACCES; return -1; }
        if (found && inject_after_get) {
            inject_after_get = 0; enqueue(s, RTM_CHANGE, 0, 777, 0, -1);
        }
        return (ssize_t)n;
    }
    er_spec s = {req.destination, req.gateway, (uint16_t)req.index, 9, (uint8_t)req.prefix,
                 !!(h.rtm_flags & RTF_IFSCOPE)};
    if (h.rtm_type == RTM_ADD) {
        add_calls++;
        if (!fail_add) table[table_count++] = s;
        if (!suppress_reply) {
            if (wrong_index) s.interface_index = 4;
            enqueue(s, wrong_type ? RTM_DELETE : RTM_ADD, h.rtm_seq + wrong_seq, h.rtm_pid, fail_add ? EEXIST : 0, -1);
        }
        if (fail_add) { errno = EEXIST; return -1; } // Still has a matching kernel error reply.
        return (ssize_t)n;
    }
    assert(h.rtm_type == RTM_DELETE); delete_calls++;
    for (int i = 0; i < table_count; ++i) if (table[i].destination == s.destination && table[i].prefix == s.prefix &&
            (scope_mode != 2 || table[i].scoped == s.scoped)) {
        table[i] = table[--table_count]; break;
    }
    if (!suppress_delete) enqueue(s, RTM_DELETE, h.rtm_seq, h.rtm_pid, 0, -1);
    return (ssize_t)n;
}
ssize_t fake_recvmsg(int fd, struct msghdr *msg, int flags) {
    assert(fd == 20 && flags == MSG_DONTWAIT);
    if (head == tail) { head = tail = 0; errno = EAGAIN; return -1; }
    assert(msg->msg_iovlen == 1 && msg->msg_iov[0].iov_len >= messages[head].length);
    memcpy(msg->msg_iov[0].iov_base, messages[head].bytes, messages[head].length);
    msg->msg_flags = messages[head].truncated ? MSG_TRUNC : 0;
    return (ssize_t)messages[head++].length;
}
int fake_poll(struct pollfd *fds, nfds_t count, int timeout) {
    assert(count == 1 && fds[0].fd == 20);
    if (head < tail) { fds[0].revents = POLLIN; return 1; }
    clock_ns += (uint64_t)timeout * 1000000u; return 0;
}
static int netmask_scenarios(void) {
    int scenarios = 0;
    unsigned char bytes[512]; struct er_message decoded;
    // Every IPv4 prefix and both /1 halves: opaque family bytes never select IPv6.
    const unsigned char families[] = {0, AF_INET, 0xff, AF_LINK, 30};
    for (unsigned family = 0; family < sizeof(families); ++family) {
        for (unsigned prefix = 0; prefix <= 32; ++prefix) {
            for (int compact = 0; compact <= 1; ++compact) {
                er_spec s = specimen(); s.destination = prefix ? 0x80000000u : 0; s.prefix = (uint8_t)prefix;
                size_t n = mask_wire(bytes, s, RTM_GET, 1, 4321, 0, -1, families[family], compact);
                assert(decode(bytes, n, &decoded));
                assert(decoded.has_mask && decoded.prefix == prefix && decoded.destination == s.destination);
                assert(decoded.index == s.interface_index && decoded.gateway == s.gateway);
                if (prefix == 1) {
                    s.destination = 0; n = mask_wire(bytes, s, RTM_GET, 1, 4321, 0, -1, families[family], compact);
                    assert(decode(bytes, n, &decoded) && decoded.prefix == 1 && decoded.mask == 0x80000000u);
                }
            }
        }
    }
    scenarios++;
    // Host routes may omit RTA_NETMASK entirely. A compact zero mask is NOT /32.
    er_spec s = specimen();
    size_t n = mask_wire(bytes, s, RTM_GET, 1, 4321, 0, -1, 0xff, 1);
    size_t offset = mask_offset(), span = wire_span(bytes[offset]);
    memmove(bytes + offset, bytes + offset + span, n - offset - span); n -= span;
    struct rt_msghdr h; memcpy(&h, bytes, sizeof(h)); h.rtm_addrs &= ~RTA_NETMASK;
    h.rtm_msglen = (uint16_t)n; memcpy(bytes, &h, sizeof(h));
    assert(decode(bytes, n, &decoded) && !decoded.has_mask && decoded.prefix == 32);
    s.destination = 0; s.prefix = 0;
    n = mask_wire(bytes, s, RTM_GET, 1, 4321, 0, RTF_UP | RTF_HOST, 0xff, 1);
    assert(!decode(bytes, n, &decoded) && decoded.decode_failure == 12); scenarios++;
    // The mask-slot exception must not permit invalid DST/GATEWAY/IFP families.
    for (unsigned slot = 0; slot < 3; ++slot) {
        n = mask_wire(bytes, specimen(), RTM_GET, 1, 4321, 0, -1, 0xff, 1);
        size_t field = slot < 2 ? sizeof(h) + slot * sizeof(struct sockaddr_in) :
                                 mask_offset() + wire_span(bytes[mask_offset()]);
        bytes[field + 1] = 0xff;
        assert(!decode(bytes, n, &decoded));
        assert(decoded.decode_failure == (slot < 2 ? 8 : 9));
    }
    scenarios++;
    // Mask lengths and alignment bounds remain enforced.
    n = mask_wire(bytes, specimen(), RTM_GET, 1, 4321, 0, -1, 0xff, 0);
    bytes[mask_offset()] = sizeof(struct sockaddr_in) + 1;
    assert(!decode(bytes, n, &decoded) && decoded.decode_failure == 5);
    n = mask_wire(bytes, specimen(), RTM_GET, 1, 4321, 0, -1, 0xff, 1);
    bytes[mask_offset()] = 255;
    assert(!decode(bytes, n, &decoded) && decoded.decode_failure == 4);
    n = mask_wire(bytes, specimen(), RTM_GET, 1, 4321, 0, -1, 0xff, 1);
    memcpy(&h, bytes, sizeof(h)); h.rtm_msglen = (uint16_t)(mask_offset() + 7); memcpy(bytes, &h, sizeof(h));
    assert(!decode(bytes, h.rtm_msglen, &decoded) && decoded.decode_failure == 4); scenarios++;
    // Non-contiguous masks, noncanonical destinations and wrong host masks still fail.
    s = specimen(); s.destination = 0x80000000u; s.prefix = 1;
    n = mask_wire(bytes, s, RTM_GET, 1, 4321, 0, -1, 0xff, 1);
    bytes[mask_offset() + offsetof(struct sockaddr_in, sin_addr)] = 0xa0;
    assert(!decode(bytes, n, &decoded) && decoded.decode_failure == 13);
    s.destination = 0x80000001u;
    n = mask_wire(bytes, s, RTM_GET, 1, 4321, 0, -1, 0xff, 1);
    assert(!decode(bytes, n, &decoded) && decoded.decode_failure == 14);
    s.destination = 0x80000000u;
    n = mask_wire(bytes, s, RTM_GET, 1, 4321, 0, RTF_UP | RTF_HOST, 0xff, 1);
    assert(!decode(bytes, n, &decoded) && decoded.decode_failure == 12); scenarios++;
    // Complete GET-only preflight with canonical target and gateway mask replies.
    for (int as_root = 0; as_root <= 1; ++as_root) {
        reset(); root = as_root; radix_replies = 1; er_context *c = er_open_query(); assert(c);
        er_result r = er_probe(c, specimen()); er_diagnostic d = er_get_diagnostic(c);
        assert(r.status == 0 && !r.token && get_calls == 2 && d.stage == ER_STAGE_GATEWAY_GET);
        assert(d.reason == ER_REASON_NONE && d.decode_field == 0 && d.mutation_attempts == 0);
        assert(er_add(c, specimen()).status == 3 && er_remove(c, 1).status == 1);
        struct er_message reply;
        assert(exchange(c, RTM_ADD, specimen(), &reply) == 1);
        assert(exchange(c, RTM_DELETE, specimen(), &reply) == 1);
        assert(add_calls == 0 && delete_calls == 0 && c->used == 0 && !er_owns(c, 1)); er_close(c);
    }
    scenarios++;
    // Shared decoder must also handle returned masks in ADD/GET/DELETE and events.
    for (unsigned prefix = 24; prefix <= 32; ++prefix) {
        reset(); radix_replies = 1; er_context *c = er_open();
        s = specimen(); s.destination = 0xc6336400u; s.prefix = (uint8_t)prefix;
        er_result r = er_add(c, s); assert(r.status == 0 && er_owns(c, r.token));
        assert(er_remove(c, r.token).status == 0 && table_count == 0);
        assert(er_get_diagnostic(c).mutation_attempts == 2 && add_calls == 1 && delete_calls == 1);
        assert(er_remove(c, r.token).status == 1 && delete_calls == 1); er_close(c);
    }
    scenarios++;
    reset(); radix_replies = 1; er_context *c = er_open(); er_result r = er_add(c, specimen());
    assert(r.status == 0); enqueue(specimen(), RTM_CHANGE, 0, 777, 0, -1);
    assert(er_drain(c) && !er_owns(c, r.token));
    assert(er_remove(c, r.token).status == 1 && delete_calls == 0); er_close(c); scenarios++;
    // A malformed mask still rejects before ADD; no write-uncertainty upgrade.
    for (int query = 1; query <= 2; ++query) {
        reset(); radix_replies = 1; c = er_open(); get_fault = 10; fault_get_index = query;
        assert(er_add(c, specimen()).status == 3);
        er_diagnostic d = er_get_diagnostic(c);
        assert(d.stage == (query == 1 ? ER_STAGE_TARGET_GET : ER_STAGE_GATEWAY_GET));
        assert(d.reason == ER_REASON_DECODE && d.mutation_attempts == 0);
        assert(d.decode_field == (query == 1 ? 13 : 12));
        assert(add_calls == 0 && delete_calls == 0 && table_count == 0); er_close(c);
    }
    scenarios++;
    return scenarios;
}
static void refresh_cycles(void) {
    reset();
    er_context *c = er_open();
    uint64_t first = 0, previous = 0;
    for (int i = 0; i < 1000; ++i) {
        er_spec s = specimen();
        s.destination += i < 3 ? i % 2 : i;
        er_result r = er_add(c, s);
        assert(r.status == 0 && er_owns(c, r.token));
        if (i == 0) first = r.token;
        else {
            assert(!er_owns(c, first) && !er_owns(c, previous));
            assert(er_remove(c, previous).status == 1 && table_count == 1);
        }
        assert(er_remove(c, r.token).status == 0 && table_count == 0);
        assert(!er_owns(c, r.token));
        previous = r.token;
    }
    assert(add_calls == 1000 && delete_calls == 1000);
    er_close(c);

    reset(); c = er_open();
    uint64_t tokens[8];
    for (int i = 0; i < 8; ++i) {
        er_spec s = specimen(); s.destination += i;
        er_result r = er_add(c, s);
        assert(r.status == 0);
        tokens[i] = r.token;
    }
    er_spec next = specimen(); next.destination += 8;
    assert(er_add(c, next).status != 0 && add_calls == 8);
    // Slot alone, the right sequence on a different live slot, unused slots
    // and token high bits must never authorize a delete.
    const uint64_t bad[] = {0, 3, tokens[3] ^ 1, tokens[3] | UINT32_MAX,
                            tokens[3] ^ (UINT64_C(1) << 63), UINT64_MAX};
    for (size_t i = 0; i < sizeof(bad) / sizeof(bad[0]); ++i) {
        assert(!er_owns(c, bad[i]));
        assert(er_remove(c, bad[i]).status == 1 && !delete_calls);
    }
    assert(er_remove(c, tokens[3]).status == 0);
    assert(!er_owns(c, 3));
    er_result replacement = er_add(c, next);
    assert(replacement.status == 0 && !er_owns(c, tokens[3]));
    assert(er_remove(c, tokens[3]).status != 0 && table_count == 8);
    tokens[3] = replacement.token;
    for (int i = 0; i < 8; ++i) assert(er_remove(c, tokens[i]).status == 0);
    assert(table_count == 0); er_close(c);

    reset(); c = er_open();
    er_result a = er_add(c, specimen());
    enqueue(specimen(), RTM_CHANGE, 0, 777, 0, -1);
    assert(er_drain(c) && !er_owns(c, a.token));
    assert(er_add(c, specimen()).status != 0 && add_calls == 1);
    assert(er_remove(c, a.token).status != 0 && delete_calls == 0);
    er_close(c);
    reset(); c = er_open(); c->sequence = INT_MAX - 2;
    assert(er_add(c, specimen()).status != 0 && !add_calls);
    er_close(c);
}
/* ADR-EX-RULE-03: one session holds scoped hosts for applications and ordinary
 * rows for websites, with separate limits and never two scopes of one key. */
static er_spec wanted(uint32_t destination, int prefix, int scoped) {
    er_spec s = specimen(); s.destination = destination; s.prefix = (uint8_t)prefix; s.scoped = (uint8_t)scoped;
    return s;
}
static int mixed_session(void) {
    int scenarios = 0;
    // Neither of the older contexts gains a scope it was not opened for.
    reset(); er_context *c = er_open();
    assert(er_add(c, wanted(0x08080808u, 32, 1)).status == 1 && !get_calls && !add_calls); er_close(c); scenarios++;

    reset(); scope_mode = 2; c = er_open_application();
    er_result anchor = er_add(c, wanted(0xdf050505u, 32, 1));
    er_result site = er_add(c, wanted(0x08080400u, 24, 0));
    er_result host = er_add(c, wanted(0x09090909u, 32, 0));
    assert(anchor.token && site.token && host.token && table_count == 3);
    assert(table[0].scoped && !table[1].scoped && !table[2].scoped);
    // The same address in the other scope is refused before any kernel call.
    int calls = get_calls;
    assert(er_add(c, wanted(0x09090909u, 32, 1)).status == 1 && er_add(c, wanted(0xdf050505u, 32, 0)).status == 1);
    assert(er_add(c, wanted(0x08080800u, 23, 0)).status == 1 && er_add(c, wanted(0x7f000001u, 32, 0)).status == 1);
    assert(er_add(c, wanted(0x08080801u, 32, 2)).status == 1 && get_calls == calls && add_calls == 3);
    // Removing an ordinary row leaves the scoped receipt alone, and the reverse.
    assert(er_remove(c, host.token).status == 0 && er_owns(c, anchor.token) && er_owns(c, site.token));
    host = er_add(c, wanted(0x09090909u, 32, 1)); assert(host.token && table[2].scoped);
    assert(er_remove(c, anchor.token).status == 0 && er_remove(c, host.token).status == 0);
    // Anyone else touching the ordinary row revokes it; it is then never deleted.
    enqueue(wanted(0x08080400u, 24, 0), RTM_CHANGE, 0, 777, 0, -1);
    int deletes = delete_calls;
    assert(er_drain(c) && !er_owns(c, site.token) && er_remove(c, site.token).status == 1 && delete_calls == deletes);
    er_close(c); scenarios++;

    // A reply that gains the scope bit is not the ordinary row that was asked for.
    reset(); scope_mode = 2; c = er_open_application();
    site = er_add(c, wanted(0x08080404u, 32, 0)); assert(site.token);
    table[0].scoped = 1;
    assert(er_remove(c, site.token).status == 1 && !delete_calls); er_close(c); scenarios++;

    // Each kind has its own limit. Neither can take the other's room.
    reset(); scope_mode = 2; c = er_open_application();
    for (uint32_t i = 0; i < ER_SESSION_LIMIT - ER_SCOPED_LIMIT; ++i) assert(er_add(c, wanted(0x08080000u + i, 32, 0)).status == 0);
    assert(er_add(c, wanted(0x08090000u, 32, 0)).status == 1);
    er_result last = {0, 0};
    for (uint32_t i = 0; i < ER_SCOPED_LIMIT; ++i) { last = er_add(c, wanted(0x09090000u + i, 32, 1)); assert(last.status == 0); }
    assert(er_owns(c, last.token) && !er_owns(c, last.token ^ 1));
    assert(er_add(c, wanted(0x090a0000u, 32, 1)).status == 1 && table_count == ER_SESSION_LIMIT && add_calls == ER_SESSION_LIMIT);
    assert(er_remove(c, last.token).status == 0 && er_add(c, wanted(0x08090000u, 32, 0)).status == 1);
    assert(er_add(c, wanted(0x090a0000u, 32, 1)).status == 0 && table_count == ER_SESSION_LIMIT);
    assert(!er_owns(c, last.token));
    er_close(c); scenarios++;
    return scenarios;
}
/* ADR-EX-INT-20: a new socket takes over rows whose receipts were lost as a whole. */
static int left_rows(void) {
    int scenarios = 0;
    reset(); scope_mode = 2; er_context *c = er_open_application();
    er_spec host = wanted(0x09090909u, 32, 1), site = wanted(0x08080400u, 24, 0);
    er_result a = er_add(c, host), b = er_add(c, site); assert(a.token && b.token);
    enqueue(wanted(0x01020304u, 32, 0), 99, 0, 777, 0, -1); // a notice nobody can read
    assert(!er_drain(c) && !er_owns(c, a.token) && !er_owns(c, b.token));
    assert(er_remove(c, a.token).status == 1 && !delete_calls && table_count == 2);
    assert(er_adopt(c, host).status == 1); // never on the socket that lost them
    er_diagnostic d = er_get_diagnostic(c); assert(d.reason == ER_REASON_EVENT && d.reply_type == 99);
    er_close(c); c = er_open_application();
    host.tunnel_index = site.tunnel_index = 0; // the tunnel may be gone
    a = er_adopt(c, host); b = er_adopt(c, site);
    assert(!a.status && !b.status && a.token != b.token && er_owns(c, a.token) && er_owns(c, b.token));
    assert(er_adopt(c, host).status == 1 && add_calls == 2 && !delete_calls);
    assert(er_remove(c, a.token).status == 0 && er_remove(c, b.token).status == 0);
    assert(!table_count && delete_calls == 2 && er_remove(c, a.token).status == 1); er_close(c); scenarios++;

    // Any difference to what we wrote, or no row at all: no receipt, no DELETE.
    for (int difference = 0; difference < 6; ++difference) {
        reset(); scope_mode = 2; c = er_open_application();
        er_spec s = wanted(0x09090909u, 32, 1); table[table_count++] = s;
        switch (difference) {
        case 0: table_count = 0; break;
        case 1: table[0].gateway++; break;
        case 2: table[0].interface_index = 4; break;
        case 3: table[0].scoped = 0; break;
        case 4: table[0].prefix = 24; table[0].destination = 0x09090900u; break;
        case 5: inject_after_get = 1; break; // touched while it is taken over
        }
        const int before = table_count;
        a = er_adopt(c, s); assert(a.status && !a.token && !er_owns(c, 1));
        assert(!delete_calls && table_count == before); er_close(c);
    }
    scenarios++;
    // The flags are part of it: a static row without our mark belongs to someone else.
    struct er_message m; memset(&m, 0, sizeof(m)); er_spec s = wanted(0x09090909u, 32, 0);
    m.destination = s.destination; m.prefix = 32; m.gateway = s.gateway; m.index = s.interface_index;
    m.has_destination = m.has_gateway = 1; m.header.rtm_flags = RTF_UP | RTF_GATEWAY | RTF_STATIC | RTF_HOST | RTF_PROTO2;
    assert(matches(&m, s)); m.header.rtm_flags &= ~RTF_PROTO2; assert(!matches(&m, s)); scenarios++;

    // Touched after the takeover: the receipt is revoked like any other.
    reset(); scope_mode = 2; c = er_open_application(); table[table_count++] = s;
    a = er_adopt(c, s); assert(a.token); enqueue(s, RTM_CHANGE, 0, 777, 0, -1);
    assert(er_remove(c, a.token).status == 1 && !delete_calls && table_count == 1); er_close(c); scenarios++;

    // Only a session socket, and only targets a session could have written.
    reset(); c = er_open(); assert(er_adopt(c, s).status == 1); er_close(c);
    c = er_open_query(); assert(er_adopt(c, s).status == 1); er_close(c);
    c = er_open_application(); assert(er_adopt(NULL, s).status == 1);
    assert(er_adopt(c, wanted(0x0a000001u, 32, 1)).status == 1 && er_adopt(c, wanted(0x08080000u, 16, 0)).status == 1);
    assert(!get_calls && !delete_calls); er_close(c); scenarios++;
    return scenarios;
}
int main(void) {
    refresh_cycles();
    int scenarios = 0;
    reset(); root = 0; assert(er_open() == NULL && sockets == 0); scenarios++;
    reset(); er_context *c = er_open(); assert(c);
    er_spec s = specimen(); s.prefix = 0; assert(er_add(c, s).status == 1 && add_calls == 0);
    s = specimen(); s.gateway = 0x7f000001; assert(er_add(c, s).status == 1 && add_calls == 0);
    s = specimen(); s.interface_index = s.tunnel_index; assert(er_add(c, s).status == 1 && add_calls == 0); er_close(c); scenarios++;
    reset(); c = er_open(); er_result added = er_add(c, specimen());
    assert(added.status == 0 && added.token && er_owns(c, added.token) && table_count == 1);
    assert(er_remove(c, added.token).status == 0 && delete_calls == 1 && table_count == 0);
    assert(er_remove(c, added.token).status == 1 && delete_calls == 1); er_close(c); scenarios++;
    reset(); c = er_open(); fail_add = 1; added = er_add(c, specimen());
    assert(added.status == 1 && added.token == 0 && delete_calls == 0 && !er_owns(c, 1)); er_close(c); scenarios++;
    reset(); c = er_open(); suppress_reply = 1; added = er_add(c, specimen());
    assert(added.status == 2 && !added.token && table_count == 1 && !er_owns(c, 1)); er_close(c); assert(delete_calls == 0); scenarios++;
    reset(); c = er_open(); wrong_seq = 1; added = er_add(c, specimen()); assert(added.status == 2 && !added.token); er_close(c); scenarios++;
    reset(); c = er_open(); wrong_type = 1; added = er_add(c, specimen()); assert(added.status == 2 && !added.token); er_close(c); scenarios++;
    reset(); c = er_open(); wrong_index = 1; added = er_add(c, specimen()); assert(added.status == 2 && !added.token); er_close(c); scenarios++;
    reset(); c = er_open(); added = er_add(c, specimen());
    enqueue(specimen(), RTM_CHANGE, 0, 777, 0, -1);
    assert(er_drain(c) && !er_owns(c, added.token)); assert(er_remove(c, added.token).status == 1 && delete_calls == 0); er_close(c); scenarios++;
    reset(); c = er_open(); added = er_add(c, specimen()); inject_after_get = 1;
    assert(er_remove(c, added.token).status == 1 && delete_calls == 0); er_close(c); scenarios++;
    reset(); c = er_open(); added = er_add(c, specimen());
    enqueue(specimen(), RTM_CHANGE, 0, 777, 0, -1); messages[tail - 1].truncated = 1;
    assert(!er_drain(c) && !er_owns(c, added.token)); assert(er_remove(c, added.token).status == 1 && delete_calls == 0); er_close(c); scenarios++;
    reset(); c = er_open(); added = er_add(c, specimen());
    enqueue(specimen(), RTM_CHANGE, 0, 777, 0, -1); messages[tail - 1].bytes[2] = 99;
    assert(!er_drain(c) && !er_owns(c, added.token)); er_close(c); scenarios++;
    reset(); c = er_open(); added = er_add(c, specimen());
    assert(er_add(c, specimen()).status == 1 && add_calls == 1); er_close(c); assert(delete_calls == 0); scenarios++;
    reset(); c = er_open(); s = specimen(); s.destination &= 0xffffff00u; s.prefix = 24;
    added = er_add(c, s); assert(added.status == 0); assert(er_remove(c, added.token).status == 0); er_close(c); scenarios++;
    reset(); c = er_open(); added = er_add(c, specimen());
    enqueue(specimen(), RTM_CHANGE, 0, 777, EACCES, -1);
    assert(er_drain(c) && er_owns(c, added.token)); assert(er_remove(c, added.token).status == 0); er_close(c); scenarios++;
    /* Query contexts may open unprivileged, but can NEVER issue mutations. */
    for (int as_root = 0; as_root <= 1; ++as_root) {
        reset(); root = as_root; c = er_open_query(); assert(c);
        er_result probed = er_probe(c, specimen()); er_diagnostic d = er_get_diagnostic(c);
        assert(probed.status == 0 && probed.token == 0 && get_calls == 2);
        assert(d.stage == ER_STAGE_GATEWAY_GET && d.reason == ER_REASON_NONE && d.mutation_attempts == 0);
        assert(c->used == 0 && !er_owns(c, 1) && add_calls == 0 && delete_calls == 0);
        assert(er_add(c, specimen()).status == 3 && er_remove(c, 1).status == 1);
        struct er_message reply;
        assert(exchange(c, RTM_ADD, specimen(), &reply) == 1);
        assert(exchange(c, RTM_DELETE, specimen(), &reply) == 1);
        assert(add_calls == 0 && delete_calls == 0 && er_get_diagnostic(c).mutation_attempts == 0);
        er_close(c); scenarios++;
    }
    /* Identical preflight failures via add and GET-only probe; never return a receipt. */
    const int reasons[] = {0, ER_REASON_TIMEOUT, ER_REASON_DECODE, ER_REASON_DECODE,
        ER_REASON_KERNEL, ER_REASON_TIMEOUT, ER_REASON_REPLY_TYPE, ER_REASON_TRUNCATED, ER_REASON_TIMEOUT};
    for (int fault = 1; fault <= 8; ++fault) {
        for (int query = 1; query <= 2; ++query) {
            for (int probe_only = 0; probe_only <= 1; ++probe_only) {
                reset(); c = probe_only ? er_open_query() : er_open();
                get_fault = fault; fault_get_index = query;
                er_result r = probe_only ? er_probe(c, specimen()) : er_add(c, specimen());
                er_diagnostic d = er_get_diagnostic(c);
                assert(r.status != 0 && (!probe_only ? r.status == 3 : 1) && r.token == 0);
                assert(d.stage == (query == 1 ? ER_STAGE_TARGET_GET : ER_STAGE_GATEWAY_GET));
                assert(d.reason == reasons[fault] && d.mutation_attempts == 0);
                if (fault == 2 || fault == 3) assert(d.decode_field > 0);
                if (fault == 4) assert(d.system_errno == EACCES && d.reply_errno == EACCES);
                if (fault == 8) assert(d.system_errno == ENETDOWN);
                assert(get_calls == query && add_calls == 0 && delete_calls == 0 && table_count == 0);
                er_drain(c); er_remove(c, 1); // cleanup must not erase the original cause
                er_diagnostic after = er_get_diagnostic(c);
                assert(after.stage == d.stage && after.reason == d.reason && after.decode_field == d.decode_field);
                er_close(c);
            }
        }
        scenarios++;
    }
    reset(); c = er_open(); get_fault = 9; fault_get_index = 1;
    assert(er_add(c, specimen()).status == 3 && er_get_diagnostic(c).reason == ER_REASON_TARGET_PATH);
    assert(add_calls == 0); er_close(c); scenarios++;
    reset(); c = er_open(); get_fault = 9; fault_get_index = 2;
    assert(er_add(c, specimen()).status == 3 && er_get_diagnostic(c).reason == ER_REASON_GATEWAY_PATH);
    assert(add_calls == 0); er_close(c); scenarios++;
    reset(); c = er_open(); inject_before_add = 1;
    assert(er_add(c, specimen()).status == 3);
    assert(er_get_diagnostic(c).stage == ER_STAGE_ADD && er_get_diagnostic(c).mutation_attempts == 0);
    assert(add_calls == 0); er_close(c); scenarios++;
    reset(); c = er_open(); suppress_reply = 1;
    assert(er_add(c, specimen()).status == 2);
    assert(er_get_diagnostic(c).stage == ER_STAGE_ADD && er_get_diagnostic(c).mutation_attempts == 1);
    assert(add_calls == 1 && table_count == 1 && delete_calls == 0); er_close(c); scenarios++;
    reset(); c = er_open(); fail_add = 1;
    assert(er_add(c, specimen()).status == 1);
    assert(er_get_diagnostic(c).reply_errno == EEXIST && er_get_diagnostic(c).mutation_attempts == 1);
    assert(add_calls == 1 && table_count == 0); er_close(c); scenarios++;
    reset(); c = er_open(); added = er_add(c, specimen()); suppress_delete = 1;
    assert(er_remove(c, added.token).status == 2);
    assert(er_get_diagnostic(c).stage == ER_STAGE_DELETE && er_get_diagnostic(c).mutation_attempts == 2);
    assert(er_remove(c, added.token).status == 1 && delete_calls == 1); er_close(c); scenarios++;
    scenarios += netmask_scenarios();
    // Only this one scoped /32 can be installed. Simulate losing the scope
    // bit in each reply independently. Never retry or delete an unscoped key.
    int stages[] = {0, RTM_ADD, RTM_GET, RTM_DELETE};
    for (int k = 0; k < 4; k++) {
        reset(); scope_mode = 1; drop_scope = stages[k];
        c = er_open_scoped_trial(); assert(c);
        assert(er_add(c, specimen()).status == 1 && !add_calls);
        s = specimen(); s.destination = 0x01010101u;
        assert(er_add(c, s).status == 1 && !add_calls); // This context has no ordinary key.
        s.scoped = 1;
        added = er_add(c, s);
        assert(add_calls == 1);
        if (drop_scope == RTM_ADD) {
            assert(added.status == 2 && !added.token && !delete_calls);
        } else {
            assert(!added.status && added.token);
            er_spec clone = s; clone.interface_index = clone.tunnel_index;
            enqueue(clone, RTM_ADD, 0, 777, 0, RTF_HOST | RTF_WASCLONED | RTF_IFSCOPE);
            assert(er_drain(c) && er_owns(c, added.token));
            er_result removed = er_remove(c, added.token);
            if (drop_scope == RTM_GET) assert(removed.status == 1 && !delete_calls);
            else if (drop_scope == RTM_DELETE) assert(removed.status == 2 && delete_calls == 1);
            else assert(!removed.status && delete_calls == 1 && !table_count);
            assert(er_add(c, s).status != 0 && add_calls == 1);
        }
        er_close(c); scenarios++;
    }
    reset(); scope_mode = 1;
    c = er_open_scoped_trial(); s = specimen(); s.destination = 0x01010101u; s.scoped = 1;
    added = er_add(c, s); assert(added.token);
    enqueue(s, RTM_CHANGE, 0, 777, 0, RTF_HOST | RTF_WASCLONED | RTF_IFSCOPE);
    assert(er_drain(c) && !er_owns(c, added.token));
    assert(er_remove(c, added.token).status == 1 && delete_calls == 0);
    er_close(c); scenarios++;
    reset(); scope_mode = 1; c = er_open_scoped_trial();
    s = specimen(); s.destination = 0xdf050505u; s.scoped = 1;
    added = er_add(c, s); assert(added.token);
    assert(er_remove(c, added.token).status == 0 && delete_calls == 1 && !table_count);
    er_close(c); scenarios++;
    reset(); scope_mode = 1; c = er_open_application(); assert(c);
    uint32_t rejected[] = {0, 0x0a000001u, 0xac100001u, 0xc0a80101u, 0xc6120001u, 0x64400001u, 0x7f000001u};
    for (size_t i = 0; i < sizeof(rejected)/sizeof(*rejected); ++i) {
        s = specimen(); s.destination = rejected[i]; s.scoped = 1;
        assert(er_add(c, s).status == 1 && !add_calls);
    }
    s = specimen(); s.prefix = 24; s.destination = 0x08080800u; s.scoped = 1;
    assert(er_add(c, s).status == 1 && !add_calls);
    s.prefix = 32; s.destination = 0xdf050505u;
    added = er_add(c, s); assert(added.token);
    s.destination = 0x08080808u;
    er_result another = er_add(c, s); assert(another.token && another.token != added.token);
    assert(er_add(c, s).status == 1 && add_calls == 2);
    assert(er_remove(c, another.token).status == 0 && er_owns(c, added.token));
    assert(er_remove(c, added.token).status == 0 && delete_calls == 2 && !table_count);
    er_close(c); scenarios++;
    scenarios += mixed_session() + left_rows();
    printf("routing-socket-adapter=PASS scenarios=%d source=ACTUAL darwin_kernel_io=TEST_DOUBLES network=NOT_APPLIED\n", scenarios);
    return 0;
}
