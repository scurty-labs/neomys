#ifndef NEOMYS_SDL3_SHIM_H
#define NEOMYS_SDL3_SHIM_H

#include <SDL3/SDL.h>
#include <SDL3/SDL_vulkan.h>
#include <stdint.h>

static inline const char *neomys_sdl3_extension_name(void *extensions, unsigned index) {
	const char *const *names = (const char *const *)extensions;
	return names[index];
}

static inline bool neomys_sdl3_create_surface(SDL_Window *window, void *instance,
	void *allocator, uint64_t *surface) {
#if defined(__ANDROID__)
	// Android can deliver a foreground event before the new ANativeWindow exists. Guard against a
	// null native window so surface recovery retries on the next frame instead of passing NULL to
	// vkCreateAndroidSurfaceKHR.
	SDL_PropertiesID props = SDL_GetWindowProperties(window);
	void *native_window = props ? SDL_GetPointerProperty(props,
		SDL_PROP_WINDOW_ANDROID_WINDOW_POINTER, NULL) : NULL;
	if (!native_window) {
		SDL_SetError("SDL window has no Android native window yet");
		return false;
	}
#endif
	VkSurfaceKHR handle = (VkSurfaceKHR)0;
	if (!SDL_Vulkan_CreateSurface(window, (VkInstance)instance,
		(const struct VkAllocationCallbacks *)allocator, &handle)) {
		return false;
	}
	*surface = (uint64_t)handle;
	return true;
}

static inline void neomys_sdl3_destroy_surface(void *instance, uint64_t surface,
	void *allocator) {
	SDL_Vulkan_DestroySurface((VkInstance)instance, (VkSurfaceKHR)surface,
		(const struct VkAllocationCallbacks *)allocator);
}

// SDL background and foreground events are not queued: SDL calls event watchers for them
// directly. This heap state records the transitions so the frame loop can act on them after it
// runs again. The state is heap allocated because V struct values can move.
typedef struct NeomysSdlLifecycle {
	volatile int suspended;
	volatile int surface_lost;
	volatile int resumed;
} NeomysSdlLifecycle;

static inline NeomysSdlLifecycle *neomys_sdl3_lifecycle_new(void) {
	return (NeomysSdlLifecycle *)SDL_calloc(1, sizeof(NeomysSdlLifecycle));
}

static inline void neomys_sdl3_lifecycle_free(NeomysSdlLifecycle *state) {
	SDL_free(state);
}

static inline bool neomys_sdl3_lifecycle_handle(NeomysSdlLifecycle *state, const SDL_Event *event) {
	if (state == NULL || event == NULL) {
		return true;
	}
	switch (event->type) {
	case SDL_EVENT_WILL_ENTER_BACKGROUND:
	case SDL_EVENT_DID_ENTER_BACKGROUND:
		state->suspended = 1;
		state->surface_lost = 1;
		break;
	case SDL_EVENT_WILL_ENTER_FOREGROUND:
	case SDL_EVENT_DID_ENTER_FOREGROUND:
		state->suspended = 0;
		state->resumed = 1;
		break;
	default:
		break;
	}
	return true;
}

static inline int neomys_sdl3_lifecycle_suspended(NeomysSdlLifecycle *state) {
	return state == NULL ? 0 : state->suspended;
}

static inline int neomys_sdl3_lifecycle_resumed(NeomysSdlLifecycle *state) {
	return state == NULL ? 0 : state->resumed;
}

static inline int neomys_sdl3_lifecycle_take_resumed(NeomysSdlLifecycle *state) {
	if (state == NULL) {
		return 0;
	}
	int value = state->resumed;
	state->resumed = 0;
	return value;
}

static inline int neomys_sdl3_lifecycle_take_surface_lost(NeomysSdlLifecycle *state) {
	if (state == NULL) {
		return 0;
	}
	int value = state->surface_lost;
	state->surface_lost = 0;
	return value;
}

#endif
