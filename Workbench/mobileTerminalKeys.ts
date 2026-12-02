import type { Terminal } from '@xterm/xterm';
import { addDisposableListener } from '../../base/browser/dom.js';
import { Gesture } from '../../base/browser/touch.js';
import { DisposableStore, toDisposable } from '../../base/common/lifecycle.js';

export function installTerminalKeys(element: HTMLElement, terminal: Terminal): DisposableStore {
	const listeners = new DisposableStore();
	const document = element.ownerDocument;
	const keys = document.createElement('div');
	keys.className = 'mobile-terminal-keys';
	keys.setAttribute('role', 'group');
	keys.setAttribute('aria-label', 'Terminal keys');
	listeners.add(Gesture.ignoreTarget(keys));
	const cursorKey = (direction: 'A' | 'B' | 'C' | 'D') =>
		(terminal.modes.applicationCursorKeysMode ? '\x1bO' : '\x1b[') + direction;
	let tap: { id: number; x: number; y: number } | undefined;

	const addKey = (parent: HTMLElement, label: string, name: string, data: () => string) => {
		const button = document.createElement('button');
		button.type = 'button';
		button.className = 'mobile-terminal-key';
		button.textContent = label;
		button.setAttribute('aria-label', name);
		parent.appendChild(button);
		const press = () => {
			terminal.focus();
			terminal.input(data(), true);
		};
		listeners.add(addDisposableListener(button, 'touchstart', event => {
			const finger = event.touches.length === 1 ? event.touches[0] : undefined;
			tap = finger && { id: finger.identifier, x: finger.clientX, y: finger.clientY };
		}));
		listeners.add(addDisposableListener(button, 'touchend', (event: TouchEvent) => {
			event.preventDefault();
			const start = tap;
			tap = undefined;
			const finger = event.changedTouches[0];
			if (start && start.id === finger?.identifier &&
				Math.hypot(start.x - finger.clientX, start.y - finger.clientY) < 10) {
				press();
			}
		}, { passive: false }));
		listeners.add(addDisposableListener(button, 'click', event => {
			event.stopPropagation();
			press();
		}));
	};

	addKey(keys, 'Esc', 'Escape', () => '\x1b');
	addKey(keys, 'Tab', 'Tab', () => '\t');
	addKey(keys, 'Ctrl+C', 'Interrupt (Ctrl+C)', () => '\x03');
	addKey(keys, '↑', 'Up Arrow', () => cursorKey('A'));
	addKey(keys, '↓', 'Down Arrow', () => cursorKey('B'));
	const cursor = document.createElement('div');
	cursor.className = 'mobile-terminal-cursor';
	cursor.setAttribute('role', 'group');
	cursor.setAttribute('aria-label', 'Cursor keys');
	keys.appendChild(cursor);
	addKey(cursor, '←', 'Left Arrow', () => cursorKey('D'));
	addKey(cursor, '→', 'Right Arrow', () => cursorKey('C'));

	// Keep the software keyboard open when a key is tapped.
	listeners.add(addDisposableListener(keys, 'mousedown', event => event.preventDefault()));
	let drag: { id: number; x: number } | undefined;
	listeners.add(addDisposableListener(cursor, 'pointerdown', event => {
		if (event.isPrimary && event.pointerType === 'touch') {
			drag = { id: event.pointerId, x: event.clientX };
		}
	}));
	listeners.add(addDisposableListener(cursor, 'pointermove', event => {
		if (drag?.id !== event.pointerId) { return; }
		const steps = Math.trunc((event.clientX - drag.x) / 12);
		if (steps === 0) { return; }
		tap = undefined;
		if (!cursor.hasPointerCapture(event.pointerId)) {
			// Retarget the resulting click to the group once the touch becomes a drag.
			cursor.setPointerCapture(event.pointerId);
			terminal.focus();
		}
		drag.x += steps * 12;
		terminal.input(cursorKey(steps < 0 ? 'D' : 'C').repeat(Math.abs(steps)), true);
	}));
	const endDrag = (event: PointerEvent) => {
		if (drag?.id === event.pointerId) { drag = undefined; }
	};
	listeners.add(addDisposableListener(cursor, 'pointerup', endDrag));
	listeners.add(addDisposableListener(cursor, 'pointercancel', endDrag));

	element.classList.add('mobile-terminal-has-keys');
	element.appendChild(keys);
	listeners.add(toDisposable(() => {
		element.classList.remove('mobile-terminal-has-keys');
		keys.remove();
	}));
	return listeners;
}
