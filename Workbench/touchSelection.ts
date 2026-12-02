import { addDisposableListener } from '../../../base/browser/dom.js';
import { EventType } from '../../../base/browser/touch.js';
import { DisposableStore } from '../../../base/common/lifecycle.js';

export function installTouchSelection(node: HTMLElement, select: (x: number, y: number, extend: boolean) => void) {
	const listeners = new DisposableStore();
	let start: { id: number; x: number; y: number; time: number } | undefined;
	let selecting = false;

	listeners.add(addDisposableListener(node, 'touchstart', (event: TouchEvent) => {
		const touch = event.touches.length === 1 ? event.changedTouches[0] : undefined;
		start = touch && { id: touch.identifier, x: touch.clientX, y: touch.clientY, time: event.timeStamp };
		selecting = false;
	}, { passive: true }));
	listeners.add(addDisposableListener(node, 'touchmove', (event: TouchEvent) => {
		if (!start) { return; }
		const touch = event.changedTouches[0];
		if (event.touches.length !== 1 || touch.identifier !== start.id) {
			start = undefined;
			selecting = false;
			return;
		}
		if (!selecting) {
			if (Math.hypot(touch.clientX - start.x, touch.clientY - start.y) < 6) { return; }
			if (event.timeStamp - start.time < 400) {
				start = undefined;
				return;
			}
			selecting = true;
			select(start.x, start.y, false);
		}
		event.preventDefault();
		select(touch.clientX, touch.clientY, true);
	}, { passive: false }));
	for (const type of ['touchend', 'touchcancel']) {
		listeners.add(addDisposableListener(node, type, () => { start = undefined; }));
	}
	// Let Monaco track the touch, but suppress its scroll, tap, and inertia
	// when we have claimed this gesture as a selection.
	for (const type of [EventType.Change, EventType.Tap, EventType.Contextmenu]) {
		listeners.add(addDisposableListener(node, type, event => {
			if (selecting || (start && type === EventType.Change)) { event.stopImmediatePropagation(); }
		}, true));
	}
	return listeners;
}
