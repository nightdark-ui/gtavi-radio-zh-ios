#ifndef GS_CHIAKI_BRIDGE_H
#define GS_CHIAKI_BRIDGE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// P4：chiaki-ng 链接探针（真机返回 1，模拟器返回 0）
int gs_chiaki_linked(void);

/// 发现到的主机信息（由 C 侧回调给出，字符串仅在回调期间有效）
typedef struct gs_discovered_host_t
{
    const char *host_id;
    const char *host_name;
    const char *host_addr;
    int is_ps5;
    int state;            // 0 unknown / 1 ready / 2 standby
    int request_port;
    const char *app_name; // 正在运行的游戏（可能为空）
} gs_discovered_host;

typedef void (*gs_host_cb)(const gs_discovered_host *host, void *user);

/// 局域网搜索 PS5/PS4，阻塞 timeout_ms；每发现一台回调一次。返回发现数量（<0 表示失败）
int gs_chiaki_discover(int timeout_ms, gs_host_cb cb, void *user);

#ifdef __cplusplus
}
#endif

#endif
