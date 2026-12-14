// Runs when the library loads (before main): hands over to Swift (Boot.swift).
extern void vzor_native_boot(void);
__attribute__((constructor)) static void vzor_native_load(void) { vzor_native_boot(); }
