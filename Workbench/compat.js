globalThis._VSCODE_FILE_ROOT = new URL('./out/', location.href).href;
if (!globalThis.requestIdleCallback) {
    globalThis.requestIdleCallback = callback => setTimeout(() => {
        const until = performance.now() + 16;
        callback({ didTimeout: false, timeRemaining: () => Math.max(0, until - performance.now()) });
    }, 1);
    globalThis.cancelIdleCallback = clearTimeout;
}
