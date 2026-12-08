// gamesub_c_api.h — 把 Android 版 JNI 入口换成纯 C 入口，Swift / Obj-C / Obj-C++ 都能直接调。
// 与上游 C++20 内核（v1.1.1）一一对应，只做薄封装，不做任何算法修改。
#ifndef GAMESUB_C_API_H
#define GAMESUB_C_API_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct GS_Index GS_Index;
typedef struct GS_Session GS_Session;

// 与 gamesub::StepSnapshot 的前 24 个字段一一对应（顺序与 Android 版 DoubleArray 完全一致）
typedef struct GS_StepSnapshot {
    double state;
    double track_n;
    double pos_sec;
    double confidence;
    double votes;
    double level_db;
    double match_ms;
    double revision;
    double lib_index;
    double active_domain;
    double match_stage;
    double hit_view_id;
    double effective_channels;
    double physical_channels;
    double fake_stereo;
    double tau_samples;
    double tau_ms;
    double coherence;
    double voice_snr_db;
    double step_ema_ms;
    double throttle_level;
    double worker_threads;
    double ctx_active;
    double ctx_slot;
    // 背景域（前景 NPC/警用抢占时，背景电台仍在跟踪）
    double bg_state;
    double bg_lib_index;
    double bg_track_n;
    double bg_pos_sec;
} GS_StepSnapshot;

// ---------------- 指纹索引（mmap，只读） ----------------
GS_Index *gs_index_open(const char *path, char *errbuf, size_t errbuf_len);
int gs_index_set_durations(GS_Index *index, const double *durations, size_t count);
uint32_t gs_index_track_count(const GS_Index *index);
void gs_index_close(GS_Index *index);

// ---------------- 识别会话 ----------------
// 先 new，再逐个 add_index（顺序决定 lib_index），最后 prepare(采样率, 声道数)。
GS_Session *gs_session_new(void);
void gs_session_add_index(GS_Session *session, GS_Index *index, int role); // role: 0=背景电台/音乐, 1=NPC
int gs_session_prepare(GS_Session *session, int input_sample_rate, int channels, char *errbuf, size_t errbuf_len);
void gs_session_destroy(GS_Session *session);

void gs_session_configure(GS_Session *session, double silence_db, int min_votes, double margin, double mic_gain);
void gs_session_configure_advanced(GS_Session *session, int sensitivity_mode, int mic_policy); // 0=标准 1=均衡 2=极限
int gs_session_attach_npc_conversations(GS_Session *session, const char *conv_bin_path, char *errbuf, size_t errbuf_len);
int gs_session_attach_police(GS_Session *session, const char *fp_index_path, const char *pack_dir,
                             const double *durations, size_t durations_count, int police_lib_index,
                             char *errbuf, size_t errbuf_len);
void gs_session_set_police_enabled(GS_Session *session, int enabled);
void gs_session_reset(GS_Session *session);

// 采集线程调用：交错 float / int16，frames = 每声道帧数
void gs_session_push_interleaved_float(GS_Session *session, const float *pcm, size_t frames);
void gs_session_push_interleaved_pcm16(GS_Session *session, const int16_t *pcm, size_t frames);

// 工作线程调用（约 250–500ms 一次），now_sec 用单调时钟
void gs_session_step(GS_Session *session, double now_sec, GS_StepSnapshot *out);

// 返回写入字节数；保证 NUL 结尾
int gs_session_drain_debug_report(GS_Session *session, char *buf, size_t buflen);

#ifdef __cplusplus
}
#endif

#endif // GAMESUB_C_API_H
