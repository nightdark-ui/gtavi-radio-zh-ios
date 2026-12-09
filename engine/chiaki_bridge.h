#ifndef GS_CHIAKI_BRIDGE_H
#define GS_CHIAKI_BRIDGE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// P4：chiaki-ng 链接探针（真机返回 1，模拟器返回 0）
int gs_chiaki_linked(void);

/// 发现到的主机信息（字符串仅在回调期间有效）
typedef struct gs_discovered_host_t
{
    const char *host_id;
    const char *host_name;
    const char *host_addr;
    int is_ps5;
    int state;            // 0 unknown / 1 ready / 2 standby
    int request_port;
    const char *app_name;
} gs_discovered_host;

typedef void (*gs_host_cb)(const gs_discovered_host *host, void *user);

/// 局域网搜索 PS5/PS4，阻塞 timeout_ms。返回发现数量（<0 失败）
int gs_chiaki_discover(int timeout_ms, gs_host_cb cb, void *user);

/// 会话事件（type 与 ChiakiEventType 对齐，text 为可读描述）
typedef void (*gs_event_cb)(int type, const char *text, void *user);

/// 建立串流会话。
/// host: IP 或主机名；regist_key_hex: chiaki 配置里的 rp_regist_key（十六进制）；
/// psn_account_id_b64: PSN 账号 ID（Base64）；ps5: 0/1
/// 返回 0 成功，<0 失败
int gs_chiaki_connect(const char *host, const char *regist_key_hex,
                      const char *morning_hex, const char *psn_account_id_b64, int ps5,
                      gs_event_cb cb, void *user);

/// 本地注册主机（不需要 PSN token）：psn_online_id 为你的 PSN 在线 ID，
/// pin 为主机屏幕上显示的配对码。成功后回调 registered key（十六进制）。
typedef void (*gs_regist_cb)(int ok, const char *regist_key_hex, const char *morning_hex, const char *nickname, void *user);
int gs_chiaki_register(const char *host, const char *psn_online_id, const char *pin, int ps5,
                       gs_regist_cb cb, void *user);

/// 提交主机屏幕上显示的 4 位配对码
int gs_chiaki_set_pin(const char *pin);

void gs_chiaki_disconnect(void);

/// 把串流解码出的 PCM 直接推给识别引擎（传 GS_Session 指针，可为 NULL 关闭）
void gs_chiaki_set_engine(void *engine_session);

/// 解码统计：decoded=已解码帧数，samples=累计样点数
void gs_chiaki_decoded_stats(int *decoded, int *samples);

/// 音频接收统计（用于确认 Takion 音频通道是否打通）
void gs_chiaki_audio_stats(int *frames, int *channels, int *rate, int *bits, int *last_bytes);

#ifdef __cplusplus
}
#endif

#endif
