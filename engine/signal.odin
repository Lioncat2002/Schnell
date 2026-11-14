package engine

Signal :: struct($T: typeid) {
    listeners: [dynamic]proc(T),
}

signal_connect :: proc(sig: ^Signal($T), listener: proc(T)) {
    append(&sig.listeners, listener)
}

signal_emit :: proc(sig: ^Signal($T), data: T) {
    for listener in sig.listeners {
        listener(data)
    }
}

signal_disconnect_all :: proc(sig: ^Signal($T)) {
    clear(&sig.listeners)
}