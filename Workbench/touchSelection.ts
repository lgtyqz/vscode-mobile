import { addDisposableListener } from '../../../base/browser/dom.js';
import { EventType } from '../../../base/browser/touch.js';
import { DisposableStore } from '../../../base/common/lifecycle.js';
import { clientPointFromPage } from './touchCoordinates.js';

export function installTouchSelection(
	node: HTMLElement,
	select: (x: number, y: number, count: number, extend: boolean) => void,
	focus: () => void
) {
	const listeners = new DisposableStore();
	let start: { id: number; pageX: number; pageY: number; time: number } | undefined;
	let lastTap: { pageX: number; pageY: number; time: number } | undefined;
	let gesture: 'pending' | 'scroll' | 'selection' | 'finished' = 'finished';

	listeners.add(addDisposableListener(node, 'touchstart', (event: TouchEvent) => {
		const touch = event.touches.length === 1 ? event.changedTouches[0] : undefined;
		start = touch && { id: touch.identifier, pageX: touch.pageX, pageY: touch.pageY, time: event.timeStamp };
		gesture = start ? 'pending' : 'finished';
	}, { passive: true }));

	listeners.add(addDisposableListener(node, 'touchmove', (event: TouchEvent) => {
		if (!start) { return; }
		const touch = Array.from(event.changedTouches).find(touch => touch.identifier === start?.id);
		if (!touch || event.touches.length !== 1) { return; }
		if (gesture === 'pending') {
			if (Math.hypot(touch.pageX - start.pageX, touch.pageY - start.pageY) < 7) { return; }
			lastTap = undefined;
			if (event.timeStamp - start.time < 400) {
				gesture = 'scroll';
				return;
			}
			gesture = 'selection';
			selectPoint(start, 1, false);
		}
		if (gesture === 'selection') {
			event.preventDefault();
			selectPoint(touch, 1, true);
		}
	}, { passive: false }));

	listeners.add(addDisposableListener(node, 'touchend', (event: TouchEvent) => {
		if (!start) { return; }
		const touch = Array.from(event.changedTouches).find(touch => touch.identifier === start?.id);
		if (!touch) { return; }
		const { pageX, pageY } = touch;
		if (gesture === 'pending') {
			const isHold = event.timeStamp - start.time >= 400;
			const isDoubleTap = lastTap !== undefined && event.timeStamp - lastTap.time < 350
				&& Math.hypot(pageX - lastTap.pageX, pageY - lastTap.pageY) < 24;
			const count = isHold || isDoubleTap ? 2 : 1;
			lastTap = count === 1 ? { pageX, pageY, time: event.timeStamp } : undefined;
			selectPoint(touch, count, false);
			focus();
			event.preventDefault();
			if (count === 2) { showMenu(); }
			gesture = 'finished';
		} else if (gesture === 'selection') {
			selectPoint(touch, 1, true);
			focus();
			event.preventDefault();
			showMenu();
		}
		start = undefined;
	}, { passive: false }));

	listeners.add(addDisposableListener(node, 'touchcancel', () => {
		start = undefined;
		lastTap = undefined;
		if (gesture !== 'selection') { gesture = 'finished'; }
	}));

	// The workbench still supplies panning and inertia. Only a swipe drives it.
	listeners.add(addDisposableListener(node, EventType.Change, event => {
		if (gesture !== 'scroll') { event.stopImmediatePropagation(); }
	}, true));
	for (const type of [EventType.Tap, EventType.Contextmenu]) {
		listeners.add(addDisposableListener(node, type, event => event.stopImmediatePropagation(), true));
	}

	function selectPoint(point: { pageX: number; pageY: number }, count: number, extend: boolean) {
		const { x, y } = clientPointFromPage(point, node.ownerDocument);
		select(x, y, count, extend);
	}

	function showMenu() {
		node.dispatchEvent(new CustomEvent('iphone-editor-touch-menu', { bubbles: true }));
	}
	return listeners;
}
