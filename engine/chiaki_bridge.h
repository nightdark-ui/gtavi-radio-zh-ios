#ifndef GS_CHIAKI_BRIDGE_H
#define GS_CHIAKI_BRIDGE_H

#ifdef __cplusplus
extern "C" {
#endif

/// P4：chiaki-ng 链接探针
/// 返回 1 表示 chiaki 的 session API 已成功链入本 App（可进入下一步：PSN 登录 / 会话）
int gs_chiaki_linked(void);

#ifdef __cplusplus
}
#endif

#endif
