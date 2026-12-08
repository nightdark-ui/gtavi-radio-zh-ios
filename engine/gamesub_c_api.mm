// gamesub_c_api.mm — C façade，替代 Android 的 engine_jni.cpp。
// 除字符串/句柄编组外与 JNI 版本逐行等价，不触碰任何 DSP/匹配逻辑。
#include "gamesub_c_api.h"

#include "fp_index.hpp"
#include "recognition_session.hpp"

#include <algorithm>
#include <cstring>
#include <exception>
#include <memory>
#include <string>
#include <vector>

#include <os/log.h>

namespace {

#define GS_LOGE(...) os_log_error(OS_LOG_DEFAULT, __VA_ARGS__)

void copy_err(char *buf, size_t len, const std::string &msg) {
    if (!buf || len == 0) return;
    const size_t n = std::min(msg.size(), len - 1);
    std::memcpy(buf, msg.data(), n);
    buf[n] = '\0';
}

} // namespace

struct GS_Index {
    std::shared_ptr<gamesub::FpIndex> impl;
};

struct GS_Session {
    std::vector<std::shared_ptr<gamesub::FpIndex>> indices;
    std::vector<int> roles;
    std::unique_ptr<gamesub::RecognitionSession> impl;
    int rate = 48000;
    int channels = 1;
};

extern "C" {

// ---------------- 索引 ----------------

GS_Index *gs_index_open(const char *path, char *errbuf, size_t errbuf_len) {
    if (!path) {
        copy_err(errbuf, errbuf_len, "null path");
        return nullptr;
    }
    auto idx = std::make_shared<gamesub::FpIndex>();
    std::string err;
    if (!idx->open(path, err)) {
        copy_err(errbuf, errbuf_len, err.empty() ? "open failed" : err);
        GS_LOGE("gs_index_open failed: %{public}s", err.c_str());
        return nullptr;
    }
    return new GS_Index{std::move(idx)};
}

int gs_index_set_durations(GS_Index *index, const double *durations, size_t count) {
    if (!index || !index->impl) return 0;
    if (!durations || count == 0) return 0;
    std::vector<double> durs(durations, durations + count);
    index->impl->set_track_durations(std::move(durs));
    return 1;
}

uint32_t gs_index_track_count(const GS_Index *index) {
    return (index && index->impl) ? index->impl->track_count() : 0u;
}

void gs_index_close(GS_Index *index) { delete index; }

// ---------------- 会话 ----------------

GS_Session *gs_session_new(void) { return new GS_Session(); }

void gs_session_add_index(GS_Session *session, GS_Index *index, int role) {
    if (!session || !index || !index->impl) return;
    session->indices.push_back(index->impl);
    session->roles.push_back(role);
}

int gs_session_prepare(GS_Session *session, int input_sample_rate, int channels, char *errbuf, size_t errbuf_len) {
    if (!session) {
        copy_err(errbuf, errbuf_len, "null session");
        return 0;
    }
    if (session->indices.empty()) {
        copy_err(errbuf, errbuf_len, "no index attached");
        return 0;
    }
    try {
        session->impl = std::make_unique<gamesub::RecognitionSession>(
            session->indices, input_sample_rate, channels, session->roles);
    } catch (const std::exception &e) {
        copy_err(errbuf, errbuf_len, e.what());
        GS_LOGE("gs_session_prepare threw: %{public}s", e.what());
        return 0;
    } catch (...) {
        copy_err(errbuf, errbuf_len, "unknown exception");
        return 0;
    }
    session->rate = input_sample_rate;
    session->channels = channels;
    return 1;
}

void gs_session_destroy(GS_Session *session) { delete session; }

void gs_session_configure(GS_Session *session, double silence_db, int min_votes, double margin, double mic_gain) {
    if (!session || !session->impl) return;
    session->impl->configure(silence_db, min_votes, margin, mic_gain);
}

void gs_session_configure_advanced(GS_Session *session, int sensitivity_mode, int mic_policy) {
    if (!session || !session->impl) return;
    session->impl->configure_advanced(sensitivity_mode, mic_policy);
}

int gs_session_attach_npc_conversations(GS_Session *session, const char *conv_bin_path, char *errbuf, size_t errbuf_len) {
    if (!session || !session->impl || !conv_bin_path) {
        copy_err(errbuf, errbuf_len, "bad args");
        return 0;
    }
    std::string err;
    const bool ok = session->impl->attach_npc_conversations(std::string(conv_bin_path), err);
    if (!ok) {
        copy_err(errbuf, errbuf_len, err);
        GS_LOGE("attach_npc_conversations failed: %{public}s", err.c_str());
    }
    return ok ? 1 : 0;
}

int gs_session_attach_police(GS_Session *session, const char *fp_index_path, const char *pack_dir,
                             const double *durations, size_t durations_count, int police_lib_index,
                             char *errbuf, size_t errbuf_len) {
    if (!session || !session->impl || !fp_index_path || !pack_dir) {
        copy_err(errbuf, errbuf_len, "bad args");
        return 0;
    }
    std::vector<double> durs;
    if (durations && durations_count > 0) durs.assign(durations, durations + durations_count);
    std::string err;
    const bool ok = session->impl->attach_police(
        std::string(fp_index_path), std::string(pack_dir), durs,
        static_cast<uint32_t>(police_lib_index), err);
    if (!ok) {
        copy_err(errbuf, errbuf_len, err);
        GS_LOGE("attach_police failed: %{public}s", err.c_str());
    }
    return ok ? 1 : 0;
}

void gs_session_set_police_enabled(GS_Session *session, int enabled) {
    if (!session || !session->impl) return;
    session->impl->set_police_enabled(enabled != 0);
}

void gs_session_reset(GS_Session *session) {
    if (!session || !session->impl) return;
    session->impl->reset();
}

void gs_session_push_interleaved_float(GS_Session *session, const float *pcm, size_t frames) {
    if (!session || !session->impl || !pcm || frames == 0) return;
    session->impl->push_interleaved_float(pcm, frames);
}

void gs_session_push_interleaved_pcm16(GS_Session *session, const int16_t *pcm, size_t frames) {
    if (!session || !session->impl || !pcm || frames == 0) return;
    session->impl->push_interleaved_pcm16(pcm, frames);
}

void gs_session_step(GS_Session *session, double now_sec, GS_StepSnapshot *out) {
    if (!out) return;
    std::memset(out, 0, sizeof(*out));
    out->level_db = -100.0;
    out->effective_channels = 1;
    out->physical_channels = 1;
    out->worker_threads = 1;
    if (!session || !session->impl) return;

    const gamesub::StepSnapshot snap = session->impl->step(now_sec);
    out->state = static_cast<double>(snap.state);
    out->track_n = static_cast<double>(snap.track_n);
    out->pos_sec = snap.pos_sec;
    out->confidence = snap.confidence;
    out->votes = static_cast<double>(snap.votes);
    out->level_db = snap.level_db;
    out->match_ms = snap.match_ms;
    out->revision = static_cast<double>(snap.revision);
    out->lib_index = static_cast<double>(snap.lib_index);
    out->active_domain = static_cast<double>(snap.active_domain);
    out->match_stage = static_cast<double>(snap.match_stage);
    out->hit_view_id = static_cast<double>(snap.hit_view_id);
    out->effective_channels = static_cast<double>(snap.effective_channels);
    out->physical_channels = static_cast<double>(snap.physical_channels);
    out->fake_stereo = snap.fake_stereo ? 1.0 : 0.0;
    out->tau_samples = snap.tau_samples;
    out->tau_ms = snap.tau_ms;
    out->coherence = snap.coherence;
    out->voice_snr_db = snap.voice_snr_db;
    out->step_ema_ms = snap.step_ema_ms;
    out->throttle_level = static_cast<double>(snap.throttle_level);
    out->worker_threads = static_cast<double>(snap.worker_threads);
    out->ctx_active = snap.ctx_active ? 1.0 : 0.0;
    out->ctx_slot = static_cast<double>(snap.ctx_slot);
    out->bg_state = static_cast<double>(snap.bg_state);
    out->bg_lib_index = static_cast<double>(snap.bg_lib_index);
    out->bg_track_n = static_cast<double>(snap.bg_track_n);
    out->bg_pos_sec = snap.bg_pos_sec;
}

int gs_session_drain_debug_report(GS_Session *session, char *buf, size_t buflen) {
    if (!buf || buflen == 0) return 0;
    buf[0] = '\0';
    if (!session || !session->impl) return 0;
    const std::string report = session->impl->drain_debug_report();
    const size_t n = std::min(report.size(), buflen - 1);
    std::memcpy(buf, report.data(), n);
    buf[n] = '\0';
    return static_cast<int>(n);
}

} // extern "C"
