//
//  Bridge.h — Swift ↔ C++ 内核的唯一桥接点
//  所有游戏识别逻辑都在 engine/vendor 的原版 C++20 里，这里只暴露 C 接口。
//

#import "gamesub_c_api.h"
#include "chiaki_bridge.h"
