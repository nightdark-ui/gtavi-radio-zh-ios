#include "chiaki_bridge.h"

#include <TargetConditionals.h>

#if !TARGET_OS_SIMULATOR
#include <chiaki/session.h>
#include <chiaki/log.h>

/// 只做符号引用，不建立会话：确保 chiaki 的目标文件真的被链接进 App。
int gs_chiaki_linked(void)
{
    const void *fns[] = {
        (const void *)chiaki_session_init,
        (const void *)chiaki_session_start,
        (const void *)chiaki_session_stop,
        (const void *)chiaki_session_fini,
        (const void *)chiaki_session_join,
    };
    const unsigned n = (unsigned)(sizeof(fns) / sizeof(fns[0]));
    for (unsigned i = 0; i < n; i++) {
        if (!fns[i]) {
            return 0;
        }
    }
    return 1;
}

#else  // 模拟器：静态库只有 arm64 真机切片

int gs_chiaki_linked(void)
{
    return 0;
}

#endif
