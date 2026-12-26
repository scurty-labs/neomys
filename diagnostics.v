module neomys

import time
import neomys.vulkan

type DebugMessengerCreateFn = fn (instance vulkan.Instance, create_info &vulkan.DebugUtilsMessengerCreateInfoEXT, allocator &vulkan.AllocationCallbacks, messenger &vulkan.DebugUtilsMessengerEXT) vulkan.Result
type DebugMessengerDestroyFn = fn (instance vulkan.Instance, messenger vulkan.DebugUtilsMessengerEXT, allocator &vulkan.AllocationCallbacks)
type DebugCmdBeginFn = fn (cmd vulkan.CommandBuffer, label &vulkan.DebugUtilsLabelEXT)
type DebugCmdEndFn = fn (cmd vulkan.CommandBuffer)

// A validation message with the layer's stable message id separated from its prose. Keeping the id
// makes logs and test expectations stable across driver wording changes; an empty id_name means the
// layer did not provide one.
pub struct ValidationMessage {
pub:
	severity  string
	id_name   string
	id_number i32
	message   string
}

struct ValidationSink {
mut:
	messages []ValidationMessage
}

// Receives validation-layer messages and stores up to 256 of them in the renderer's sink. Errors are
// also printed to stderr so a failed test shows the cause.
fn validation_callback(severity u32, _types u32, data &vulkan.DebugUtilsMessengerCallbackDataEXT,
	user_data voidptr) u32 {
	if user_data == unsafe { nil } {
		return 0
	}
	mut sink := unsafe { &ValidationSink(user_data) }
	if sink.messages.len >= 256 {
		return 0
	}
	level := if severity & vulkan.debug_utils_message_severity_error_bit_ext != 0 {
		'error'
	} else if severity & vulkan.debug_utils_message_severity_warning_bit_ext != 0 {
		'warning'
	} else {
		'info'
	}
	text := if data.p_message != unsafe { nil } {
		unsafe { cstring_to_vstring(data.p_message) }
	} else {
		''
	}
	id_name := if data.p_message_id_name != unsafe { nil } {
		unsafe { cstring_to_vstring(data.p_message_id_name) }
	} else {
		''
	}
	if level == 'error' {
		debug_log('${id_name}: ${text}')
	} else if level == 'warning' {
		debug_log('${id_name}: ${text}')
	} else {
		debug_log('${id_name}: ${text}')
	}
	sink.messages << ValidationMessage{
		severity:  level
		id_name:   id_name
		id_number: data.message_id_number
		message:   text
	}
	if level == 'error' {
		eprintln(text)
	}
	return 0
}

// TimerScope is the start record returned by begin_timer. Pass it to end_timer to store the elapsed
// milliseconds under its name.
pub struct TimerScope {
pub:
	name  string
	start time.Time
}

// Starts a named CPU timer. Pair it with end_timer; the renderer stores the result under the same
// name for timer_ms.
pub fn (mut r Renderer) begin_timer(name string) TimerScope {
	return TimerScope{
		name:  name
		start: time.now()
	}
}

// Stops a timer started by begin_timer and stores its elapsed milliseconds. It also writes the value
// to the debug log in a V debug build.
pub fn (mut r Renderer) end_timer(scope TimerScope) f32 {
	elapsed := f32(time.since(scope.start).microseconds()) / 1000.0
	r.timers[scope.name] = elapsed
	debug_log('${scope.name}: ${elapsed:.3f} ms')
	return elapsed
}

// Returns the last recorded time for a named timer, or -1 when the name was never timed.
pub fn (r &Renderer) timer_ms(name string) f32 {
	return r.timers[name] or { -1 }
}

// Begins a debug-utils label on the active command buffer. It is a no-op when the instance does not
// expose VK_EXT_debug_utils; end_debug_label still balances the call.
pub fn (mut r Renderer) begin_debug_label(name string) ! {
	if !r.frame_active {
		return error('begin_debug_label called outside a frame')
	}
	r.debug_label_depth++
	debug_log('begin ${name}')
	if r.device.debug_utils {
		label := vulkan.DebugUtilsLabelEXT{
			s_type:       .debug_utils_label_ext
			p_label_name: vulkan.cstr(name)
			color:        [f32(0.35), 0.55, 0.95, 1.0]!
		}
		if r.device.debug_begin_proc != unsafe { nil } {
			begin := unsafe { DebugCmdBeginFn(r.device.debug_begin_proc) }
			begin(r.frames[r.frame_index].cmd, &label)
		}
	}
}

// Ends the most recent debug-utils label on the active command buffer. It rejects an unmatched end
// and balances begin_debug_label.
pub fn (mut r Renderer) end_debug_label() ! {
	if !r.frame_active {
		return error('end_debug_label called outside a frame')
	}
	if r.debug_label_depth == 0 {
		return error('end_debug_label without begin_debug_label')
	}
	r.debug_label_depth--
	debug_log('end depth=${r.debug_label_depth}')
	if r.device.debug_utils {
		if r.device.debug_end_proc != unsafe { nil } {
			end := unsafe { DebugCmdEndFn(r.device.debug_end_proc) }
			end(r.frames[r.frame_index].cmd)
		}
	}
}

// Returns a copy of the validation messages collected so far. Tests use it to assert that a clean
// frame produced no warnings or errors.
pub fn (r &Renderer) validation_messages() []ValidationMessage {
	if r.device.validation_sink == unsafe { nil } {
		return []ValidationMessage{}
	}
	sink := unsafe { &ValidationSink(r.device.validation_sink) }
	return sink.messages.clone()
}
