#include "delegate-policy.hpp"
static_assert(track_delegate::default_delegate == TRACK_MP_DELEGATE_CPU);
static_assert(track_delegate::select(TRACK_MP_DELEGATE_CPU, false) == TRACK_MP_DELEGATE_CPU);
static_assert(track_delegate::select(TRACK_MP_DELEGATE_CPU, true) == TRACK_MP_DELEGATE_CPU);
static_assert(track_delegate::select(TRACK_MP_DELEGATE_GPU, false) == TRACK_MP_DELEGATE_CPU);
static_assert(track_delegate::select(TRACK_MP_DELEGATE_GPU, true) == TRACK_MP_DELEGATE_GPU);
static_assert(track_delegate::select(-1, true) == TRACK_MP_DELEGATE_CPU);
static_assert(track_delegate::select(99, true) == TRACK_MP_DELEGATE_CPU);
int main() { return 0; }
