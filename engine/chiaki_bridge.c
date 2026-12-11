#include "chiaki_bridge.h"

#include <TargetConditionals.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <pthread.h>
#include <unistd.h>

#if !TARGET_OS_SIMULATOR

#include <chiaki/session.h>
#include <chiaki/log.h>
#include <chiaki/discovery.h>
#include <chiaki/audio.h>
#include <chiaki/audioreceiver.h>
#include <chiaki/regist.h>
#include <chiaki/base64.h>
#include <opus/opus.h>
#include "gamesub_c_api.h"

static ChiakiLog gs_log;
static pthread_once_t gs_lib_init_once = PTHREAD_ONCE_INIT;
static int gs_lib_init_rc = -1;

static void gs_lib_init_once_fn(void)
{
    gs_lib_init_rc = (int)chiaki_lib_init();
}

static ChiakiSession gs_session;
static int gs_session_live = 0;
static gs_event_cb gs_ev = NULL;
static void *gs_ev_user = NULL;

/* 音频通道统计 */
static volatile int gs_audio_frames = 0;
static volatile int gs_audio_channels = 0;
static volatile int gs_audio_rate = 0;
static volatile int gs_audio_bits = 0;
static volatile int gs_audio_last = 0;

/* Opus 解码 → 识别引擎 */
static OpusDecoder *gs_opus = NULL;
static int gs_opus_rate = 0;
static int gs_opus_channels = 0;
static volatile int gs_decoded_frames = 0;
static volatile int gs_decoded_samples = 0;
static GS_Session *gs_engine = NULL;
static int16_t gs_pcm[8192];
static float gs_mono[8192];

static void gs_audio_header_cb(ChiakiAudioHeader *header, void *user)
{
    (void)user;
    if (!header) {
        return;
    }
    gs_audio_channels = header->channels;
    gs_audio_rate = (int)header->rate;
    gs_audio_bits = header->bits;

    if (gs_opus && gs_opus_rate == gs_audio_rate && gs_opus_channels == gs_audio_channels) {
        return;
    }
    if (gs_opus) {
        opus_decoder_destroy(gs_opus);
        gs_opus = NULL;
    }
    int err = 0;
    int ch = gs_audio_channels > 0 ? gs_audio_channels : 2;
    int rate = gs_audio_rate > 0 ? gs_audio_rate : 48000;
    gs_opus = opus_decoder_create(rate, ch, &err);
    if (gs_opus && err == OPUS_OK) {
        gs_opus_rate = rate;
        gs_opus_channels = ch;
    } else {
        gs_opus = NULL;
    }
}

/* buf 里是 Opus 编码帧 */
static void gs_audio_frame_cb(uint8_t *buf, size_t buf_size, void *user)
{
    (void)user;
    gs_audio_frames++;
    gs_audio_last = (int)buf_size;

    if (!gs_opus || !buf || buf_size == 0) {
        return;
    }
    int ch = gs_opus_channels;
    int max_samples = (int)(sizeof(gs_pcm) / sizeof(gs_pcm[0])) / (ch > 0 ? ch : 1);
    int samples = opus_decode(gs_opus, buf, (opus_int32)buf_size, gs_pcm, max_samples, 0);
    if (samples <= 0) {
        return;
    }
    gs_decoded_frames++;
    gs_decoded_samples += samples;

    if (!gs_engine) {
        return;
    }
    /* 立体声下混为单声道，引擎按 1 声道准备 */
    int n = samples;
    if (n > (int)(sizeof(gs_mono) / sizeof(gs_mono[0]))) {
        n = (int)(sizeof(gs_mono) / sizeof(gs_mono[0]));
    }
    if (ch == 2) {
        for (int i = 0; i < n; i++) {
            gs_mono[i] = (gs_pcm[i * 2] + gs_pcm[i * 2 + 1]) * (0.5f / 32768.0f);
        }
    } else {
        for (int i = 0; i < n; i++) {
            gs_mono[i] = gs_pcm[i] / 32768.0f;
        }
    }
    gs_session_push_interleaved_float(gs_engine, gs_mono, (size_t)n);
}

static const char *gs_quit_hint(ChiakiQuitReason reason)
{
    switch (reason) {
    case CHIAKI_QUIT_REASON_SESSION_REQUEST_UNKNOWN: return "主机没响应会话请求";
    case CHIAKI_QUIT_REASON_SESSION_REQUEST_CONNECTION_REFUSED: return "主机拒绝连接（可能已有人在串流）";
    case CHIAKI_QUIT_REASON_SESSION_REQUEST_RP_IN_USE: return "主机正被其他设备占用";
    case CHIAKI_QUIT_REASON_SESSION_REQUEST_RP_CRASH: return "主机远程游玩进程崩溃";
    case CHIAKI_QUIT_REASON_SESSION_REQUEST_RP_VERSION_MISMATCH: return "远程游玩协议版本不匹配";
    case CHIAKI_QUIT_REASON_CTRL_CONNECT_FAILED: return "控制通道连接失败（regist_key 可能不正确）";
    case CHIAKI_QUIT_REASON_CTRL_CONNECTION_REFUSED: return "控制通道被拒绝";
    case CHIAKI_QUIT_REASON_STREAM_CONNECTION_REMOTE_DISCONNECTED: return "主机断开了串流";
    case CHIAKI_QUIT_REASON_STREAM_CONNECTION_REMOTE_SHUTDOWN: return "主机关机了";
    case CHIAKI_QUIT_REASON_PSN_REGIST_FAILED: return "PSN 注册失败";
    default: return "";
    }
}

static void gs_session_event_cb(ChiakiEvent *event, void *user)
{
    (void)user;
    if (!event || !gs_ev) {
        return;
    }
    char text[160];
    text[0] = '\0';
    switch (event->type) {
    case CHIAKI_EVENT_CONNECTED:
        snprintf(text, sizeof(text), "已连接");
        break;
    case CHIAKI_EVENT_REGIST:
        snprintf(text, sizeof(text), "注册信息已收到");
        break;
    case CHIAKI_EVENT_NICKNAME_RECEIVED:
        snprintf(text, sizeof(text), "主机昵称已收到");
        break;
    case CHIAKI_EVENT_LOGIN_PIN_REQUEST:
        snprintf(text, sizeof(text), "主机请求配对码（PIN）");
        break;
    case CHIAKI_EVENT_QUIT: {
        const char *hint = gs_quit_hint(event->quit.reason);
        snprintf(text, sizeof(text), "会话结束：%s%s%s",
                 event->quit.reason_str ? event->quit.reason_str
                                        : chiaki_quit_reason_string(event->quit.reason),
                 hint[0] ? " · " : "", hint);
        break;
    }
    default:
        snprintf(text, sizeof(text), "事件 %d", (int)event->type);
        break;
    }
    gs_ev((int)event->type, text, gs_ev_user);
}

/* 把用户输入的账号串清洗成纯 ASCII：去空白、全角转半角 */
static void gs_sanitize_ascii(const char *in, char *out, size_t out_len)
{
    size_t j = 0;
    for (size_t i = 0; in && in[i] && j + 1 < out_len; i++) {
        unsigned char c = (unsigned char)in[i];
        if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
            continue;
        }
        /* UTF-8 全角区（EF BC 80..EF BD 9E）简化处理：常见全角 ASCII 用 3 字节序列 */
        if (c == 0xEF && (unsigned char)in[i+1] == 0xBC && (unsigned char)in[i+2]) {
            unsigned cp = 0xFF00 + ((unsigned char)in[i+2] - 0x80);
            if (cp >= 0xFF01 && cp <= 0xFF5E) {
                out[j++] = (char)(cp - 0xFEE0);
                i += 2;
                continue;
            }
        }
        out[j++] = (char)c;
    }
    out[j] = '\0';
}

static int hex_to_bytes(const char *hex, uint8_t *out, size_t out_len)
{
    if (!hex) {
        return -1;
    }
    size_t n = strlen(hex);
    if (n % 2 != 0 || n / 2 > out_len) {
        return -1;
    }
    for (size_t i = 0; i < n / 2; i++) {
        unsigned v = 0;
        if (sscanf(hex + i * 2, "%2x", &v) != 1) {
            return -1;
        }
        out[i] = (uint8_t)v;
    }
    return (int)(n / 2);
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
        (const void *)chiaki_session_set_audio_sink,
    };
    const unsigned n = (unsigned)(sizeof(fns) / sizeof(fns[0]));
    for (unsigned i = 0; i < n; i++) {
        if (!fns[i]) {
            return 0;
        }
    }
    return 1;
}

static void gs_disc_cb(ChiakiDiscoveryHost *host, void *user);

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

int gs_chiaki_discover(int timeout_ms, gs_host_cb cb, void *user)
{
    pthread_once(&gs_lib_init_once, gs_lib_init_once_fn);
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

int gs_chiaki_connect(const char *host, const char *regist_key_hex,
                      const char *morning_hex, const char *psn_account_id_b64, int ps5,
                      gs_event_cb cb, void *user)
{
    pthread_once(&gs_lib_init_once, gs_lib_init_once_fn);
    (void)psn_account_id_b64; // PSN 远程串流才需要，局域网可留空
    if (gs_session_live) {
        gs_chiaki_disconnect();
    }
    if (!host || !*host) {
        return -1;
    }

    chiaki_log_init(&gs_log, CHIAKI_LOG_ERROR, NULL, NULL);

    ChiakiConnectInfo info;
    memset(&info, 0, sizeof(info));
    info.ps5 = ps5 != 0;
    info.host = host;
    info.video_profile_auto_downgrade = true;
    /* 音频-only：告诉主机不要发视频流，省带宽、降 CPU、音频更稳 */
    info.audio_video_disabled = CHIAKI_VIDEO_DISABLED;
    info.enable_dualsense = false;
    info.auto_regist = false;

    if (regist_key_hex && *regist_key_hex) {
        if (hex_to_bytes(regist_key_hex, (uint8_t *)info.regist_key, sizeof(info.regist_key)) < 0) {
            return -2;
        }
    }
    if (morning_hex && *morning_hex) {
        if (hex_to_bytes(morning_hex, (uint8_t *)info.morning, sizeof(info.morning)) < 0) {
            return -6;
        }
    }

    ChiakiErrorCode err = chiaki_session_init(&gs_session, &info, &gs_log);
    if (err != CHIAKI_ERR_SUCCESS) {
        return -3;
    }

    gs_ev = cb;
    gs_ev_user = user;
    if (cb) {
        chiaki_session_set_event_cb(&gs_session, gs_session_event_cb, NULL);
    }

    ChiakiAudioSink sink;
    memset(&sink, 0, sizeof(sink));
    sink.header_cb = gs_audio_header_cb;
    sink.frame_cb = gs_audio_frame_cb;
    gs_audio_frames = 0;
    gs_audio_channels = 0;
    gs_audio_rate = 0;
    gs_audio_bits = 0;
    gs_audio_last = 0;
    chiaki_session_set_audio_sink(&gs_session, &sink);

    err = chiaki_session_start(&gs_session);
    if (err != CHIAKI_ERR_SUCCESS) {
        chiaki_session_fini(&gs_session);
        return -4;
    }
    gs_session_live = 1;
    return 0;
}


/* ---------------- 本地注册（不需要 PSN token） ---------------- */

static gs_regist_cb gs_reg_cb = NULL;
static void *gs_reg_user = NULL;
static ChiakiRegist gs_regist;
static int gs_regist_live = 0;

static void gs_regist_event_cb(ChiakiRegistEvent *event, void *user)
{
    (void)user;
    if (!event || !gs_reg_cb) {
        return;
    }
    if (event->type != CHIAKI_REGIST_EVENT_TYPE_FINISHED_SUCCESS || !event->registered_host) {
        int failed = event->type == CHIAKI_REGIST_EVENT_TYPE_FINISHED_FAILED;
        gs_reg_cb(failed ? 0 : -1, "", "", "", gs_reg_user);
        return;
    }
    ChiakiRegisteredHost *host = event->registered_host;
    char key_hex[CHIAKI_SESSION_AUTH_SIZE * 2 + 1];
    char morning_hex[0x10 * 2 + 1];
    key_hex[0] = '\0';
    morning_hex[0] = '\0';
    for (int i = 0; i < CHIAKI_SESSION_AUTH_SIZE; i++) {
        snprintf(key_hex + i * 2, 3, "%02x", (unsigned char)host->rp_regist_key[i]);
    }
    /* rp_key 就是会话加密用的 morning（见 session.c:1119） */
    for (int i = 0; i < 0x10; i++) {
        snprintf(morning_hex + i * 2, 3, "%02x", (unsigned char)host->rp_key[i]);
    }
    gs_reg_cb(1, key_hex, morning_hex, host->server_nickname, gs_reg_user);
}

int gs_chiaki_register(const char *host, const char *psn_online_id, const char *pin, int ps5,
                       gs_regist_cb cb, void *user)
{
    if (gs_regist_live) {
        chiaki_regist_stop(&gs_regist);
        chiaki_regist_fini(&gs_regist);
        gs_regist_live = 0;
    }
    if (!psn_online_id || !*psn_online_id || !pin || !*pin) {
        return -1;
    }

    pthread_once(&gs_lib_init_once, gs_lib_init_once_fn);
    chiaki_log_init(&gs_log, CHIAKI_LOG_ERROR, NULL, NULL);
    gs_reg_cb = cb;
    gs_reg_user = user;

    ChiakiRegistInfo info;
    memset(&info, 0, sizeof(info));
    info.target = ps5 ? CHIAKI_TARGET_PS5_1 : CHIAKI_TARGET_PS4_10;
    if (host && *host) {
        info.host = host;      // 指定主机（不广播）
        info.broadcast = false;
    } else {
        info.host = NULL;
        info.broadcast = true;
    }

    uint32_t pin_value = (uint32_t)strtoul(pin, NULL, 10);
    info.pin = pin_value;          // 请求里携带的 PIN
    info.console_pin = pin_value;  // 一并保存，供后续 PSN 唤醒使用

    /* PS5 需要 Account-ID（base64，解出来 8 字节）；否则当成 PSN 在线 ID */
    char cleaned[256];
    gs_sanitize_ascii(psn_online_id, cleaned, sizeof(cleaned));

    uint8_t account_id[CHIAKI_PSN_ACCOUNT_ID_SIZE];
    size_t account_id_size = sizeof(account_id);
    bool used_account_id = false;
    if (ps5) {
        if (chiaki_base64_decode(cleaned, strlen(cleaned), account_id, &account_id_size)
                == CHIAKI_ERR_SUCCESS
            && account_id_size == CHIAKI_PSN_ACCOUNT_ID_SIZE) {
            memcpy(info.psn_account_id, account_id, sizeof(account_id));
            info.psn_online_id = NULL;
            used_account_id = true;
        } else {
            /* PS5 必须用 Account-ID：解码失败就直接报错，不再静默回退成在线 ID */
            return -7;
        }
    }
    if (!used_account_id) {
        info.psn_online_id = cleaned;
    }

    ChiakiErrorCode err = chiaki_regist_start(&gs_regist, &gs_log, &info, gs_regist_event_cb, NULL);
    if (err != CHIAKI_ERR_SUCCESS) {
        return -2;
    }
    gs_regist_live = 1;
    return 0;
}

int gs_chiaki_set_pin(const char *pin)
{
    if (!gs_session_live || !pin) {
        return -1;
    }
    // PIN 以字符串形式的十进制数字提交
    uint8_t bytes[8];
    size_t n = strlen(pin);
    if (n > sizeof(bytes)) {
        n = sizeof(bytes);
    }
    for (size_t i = 0; i < n; i++) {
        bytes[i] = (uint8_t)pin[i];
    }
    return (int)chiaki_session_set_login_pin(&gs_session, bytes, n);
}

void gs_chiaki_disconnect(void)
{
    if (!gs_session_live) {
        return;
    }
    gs_session_live = 0;
    /* 先切断音频去处，避免回调继续往引擎里推 */
    gs_engine = NULL;

    chiaki_session_stop(&gs_session);
    /* 必须等线程真正退出再 fini，否则会 use-after-free 崩溃 */
    chiaki_session_join(&gs_session);
    chiaki_session_fini(&gs_session);

    if (gs_opus) {
        opus_decoder_destroy(gs_opus);
        gs_opus = NULL;
    }
}

void gs_chiaki_set_engine(void *engine_session)
{
    gs_engine = (GS_Session *)engine_session;
}

void gs_chiaki_decoded_stats(int *decoded, int *samples)
{
    if (decoded) *decoded = gs_decoded_frames;
    if (samples) *samples = gs_decoded_samples;
}

void gs_chiaki_audio_stats(int *frames, int *channels, int *rate, int *bits, int *last_bytes)
{
    if (frames) *frames = gs_audio_frames;
    if (channels) *channels = gs_audio_channels;
    if (rate) *rate = gs_audio_rate;
    if (bits) *bits = gs_audio_bits;
    if (last_bytes) *last_bytes = gs_audio_last;
}

#else  // 模拟器：静态库只有 arm64 真机切片

int gs_chiaki_linked(void) { return 0; }
int gs_chiaki_discover(int timeout_ms, gs_host_cb cb, void *user)
{
    (void)timeout_ms; (void)cb; (void)user;
    return -3;
}
int gs_chiaki_connect(const char *host, const char *regist_key_hex,
                      const char *morning_hex, const char *psn_account_id_b64, int ps5,
                      gs_event_cb cb, void *user)
{
    (void)host; (void)regist_key_hex; (void)psn_account_id_b64; (void)ps5; (void)cb; (void)user;
    return -5;
}

int gs_chiaki_set_pin(const char *pin) { (void)pin; return -1; }

int gs_chiaki_register(const char *host, const char *psn_online_id, const char *pin, int ps5,
                       gs_regist_cb cb, void *user)
{
    (void)psn_online_id; (void)pin; (void)ps5; (void)cb; (void)user;
    return -5;
}

void gs_chiaki_disconnect(void) {}
void gs_chiaki_set_engine(void *engine_session) { (void)engine_session; }
void gs_chiaki_decoded_stats(int *decoded, int *samples)
{
    if (decoded) *decoded = 0;
    if (samples) *samples = 0;
}
void gs_chiaki_audio_stats(int *frames, int *channels, int *rate, int *bits, int *last_bytes)
{
    if (frames) *frames = 0;
    if (channels) *channels = 0;
    if (rate) *rate = 0;
    if (bits) *bits = 0;
    if (last_bytes) *last_bytes = 0;
}

#endif
