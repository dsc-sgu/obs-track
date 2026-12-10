#pragma once
#include "dock-preview.hpp"
#include <obs.h>
namespace track_dock {
void register_filter(obs_source_t *, const std::shared_ptr<State>&);
void unregister_filter(obs_source_t *);
void initialize();
void shutdown();
}
