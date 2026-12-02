import type { Terminal } from '@xterm/xterm';
import { addDisposableListener } from '../../base/browser/dom.js';
import { DisposableStore } from '../../base/common/lifecycle.js';

export function installTerminalTouchScroll(screen: HTMLElement, terminal: Terminal): DisposableStore {
	const listeners = new DisposableStore();
	let gesture: { id: number; x: number; y: number; remainder: number; scrolling: boolean } | undefined;

	listeners.add(addDisposableListener(screen, 'touchstart', event => {
		const touch = event.touches.length === 1 ? event.touches[0] : undefined;
		gesture = touch ? { id: touch.identifier, x: touch.clientX, y: touch.clientY, remainder: 0, scrolling: false } : undefined;
	}));
	listeners.add(addDisposableListener(screen, 'touchmove', (event: TouchEvent) => {
		const touch = event.touches.length === 1 ? event.touches[0] : undefined;
		if (!gesture || touch?.identifier !== gesture.id) {
			gesture = undefined;
			return;
		}
		const dy = gesture.y - touch.clientY;
		if (!gesture.scrolling) {
			const dx = Math.abs(gesture.x - touch.clientX);
			if (Math.max(dx, Math.abs(dy)) < 6) { return; }
			if (dx > Math.abs(dy)) {
				gesture = undefined;
				return;
			}
			gesture.scrolling = true;
		}
		event.preventDefault();
		const rowHeight = screen.clientHeight / terminal.rows;
		if (!rowHeight) { return; }
		const pixels = dy + gesture.remainder;
		const lines = Math.trunc(pixels / rowHeight);
		gesture.y = touch.clientY;
		gesture.remainder = pixels - lines * rowHeight;
		if (lines) { terminal.scrollLines(lines); }
	}, { passive: false }));
	listeners.add(addDisposableListener(screen, 'touchend', () => { gesture = undefined; }));
	listeners.add(addDisposableListener(screen, 'touchcancel', () => { gesture = undefined; }));
	return listeners;
}
