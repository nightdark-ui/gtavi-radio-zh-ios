#include "chiaki_bridge.h"

#include <TargetConditionals.h>
#include <string.h>
#include <unistd.h>

#if !TARGET_OS_SIMULATOR

#include <chiaki/session.h>
#include <chiaki/log.h>
#include <chiaki/discovery.h>

static ChiakiLog gs_log;

typedef struct {
    gs_host_cb cb;
    void *ctx;
    int count;
} gs_disc_state;

static void gs_disc_cb(ChiakiDiscoveryHost *host, void *user)
{
    gs_disc_state *state = (gs_disc_state *)user;
    if (!state || !state->cb || !host) {
        return;
    }
    gs_discovered_host out;
    memset(&out, 0, sizeof(out));
    out.host_id = host->host_id;
    out.host_name = host->host_name;
    out.host_addr = host->host_addr;
    out.is_ps5 = chiaki_discovery_host_is_ps5(host) ? 1 : 0;
    out.state = (int)host->state;
    out.request_port = (int)host->host_request_port;
    out.app_name = host->running_app_name;
    state->cb(&out, state->ctx);
    state->count++;
}

int gs_chiaki_linked(void)
{
    const void *fns[] = {
        (const void *)chiaki_session_init,
        (const void *)chiaki_session_start,
        (const void *)chiaki_session_stop,
        (const void *)chiaki_session_fini,
        (const void *)chiaki_session_join,
        (const void *)chiaki_discovery_init,
    };
    const unsigned n = (unsigned)(sizeof(fns) / sizeof(fns[0]));
    for (unsigned i = 0; i < n; i++) {
        if (!fns[i]) {
            return 0;
        }
    }
    return 1;
}

int gs_chiaki_discover(int timeout_ms, gs_host_cb cb, void *user)
{
    chiaki_log_init(&gs_log, CHIAKI_LOG_ERROR, NULL, NULL);

    ChiakiDiscovery discovery;
    ChiakiErrorCode err = chiaki_discovery_init(&discovery, &gs_log, AF_INET);
    if (err != CHIAKI_ERR_SUCCESS) {
        return -1;
    }

    gs_disc_state state;
    state.cb = cb;
    state.ctx = user;
    state.count = 0;

    ChiakiDiscoveryThread thread;
    err = chiaki_discovery_thread_start(&thread, &discovery, gs_disc_cb, &state);
    if (err != CHIAKI_ERR_SUCCESS) {
        chiaki_discovery_fini(&discovery);
        return -2;
    }

    usleep((useconds_t)(timeout_ms > 0 ? timeout_ms : 2000) * 1000u);

    chiaki_discovery_thread_stop(&thread);
    chiaki_discovery_fini(&discovery);
    return state.count;
}

#else  // 模拟器：静态库只有 arm64 真机切片

int gs_chiaki_linked(void)
{
    return 0;
}

int gs_chiaki_discover(int timeout_ms, gs_host_cb cb, void *user)
{
    (void)timeout_ms;
    (void)cb;
    (void)user;
    return -3;
}

#endif
