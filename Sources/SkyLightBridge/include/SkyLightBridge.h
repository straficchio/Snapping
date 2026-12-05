#ifndef SKYLIGHT_BRIDGE_H
#define SKYLIGHT_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/// Load SkyLight, WindowManagement and the bridged Space operations. Safe to
/// call more than once.
bool SkyLightBridgeLoad(void);

/// The three operations the Dock sends for a Space switch. The sequence is
/// show the destination, make it current, hide the others.
bool SkyLightBridgeShowSpaces(const uint64_t *spaces, size_t count);
bool SkyLightBridgeHideSpaces(const uint64_t *spaces, size_t count);
bool SkyLightBridgeSetCurrentSpace(const char *displayUUID, uint64_t space);
/// Move windows to a managed Space after switching to it.
bool SkyLightBridgeMoveWindowsToSpace(const uint64_t *windows, size_t count,
                                      uint64_t space);

#endif
