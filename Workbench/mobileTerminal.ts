import { encodeBase64, VSBuffer } from '../../base/common/buffer.js';
import { Emitter } from '../../base/common/event.js';
import { IEmbedderTerminalPty } from '../services/terminal/common/embedderTerminalService.js';
import { iphone } from './mobileWorkspace.js';

interface TerminalOutput {
	data: string;
	exitCode?: number;
}

export class MobileTerminal implements IEmbedderTerminalPty {
	private readonly id = globalThis.crypto.randomUUID();
	private readonly output = new Emitter<string>();
	private readonly exited = new Emitter<number>();
	readonly onDidWrite = this.output.event;
	readonly onDidClose = this.exited.event;
	private readonly decoder = new TextDecoder();
	private pendingInput = Promise.resolve();
	private startup?: Promise<void>;
	private closed = false;
	private dimensions?: { columns: number; rows: number };

	constructor(private readonly didClose: (completion: Promise<unknown>) => void,
		private readonly reportError: (message: string) => void) {}

	open(columns: number, rows: number): void {
		this.output.fire('Starting Alpine Linux…\r\n');
		this.startup = iphone<void>('terminalStart', {
			id: this.id, columns: columns || 80, rows: rows || 24
		});
		void this.readOutput().catch(error => this.fail(error));
		if (this.dimensions) {
			this.setDimensions(this.dimensions.columns, this.dimensions.rows);
		}
	}

	private async readOutput(): Promise<void> {
		await this.startup;
		while (!this.closed) {
			const result = await iphone<TerminalOutput>('terminalRead', { id: this.id });
			if (this.closed) { return; }
			const bytes = Uint8Array.from(atob(result.data), char => char.charCodeAt(0));
			this.output.fire(this.decoder.decode(bytes, { stream: result.exitCode === undefined }));
			if (result.exitCode !== undefined) {
				this.exited.fire(result.exitCode);
				this.close();
				return;
			}
			await new Promise(resolve => setTimeout(resolve, bytes.length ? 20 : 70));
		}
	}

	handleInput(data: string): void {
		const startup = this.startup;
		if (this.closed || !startup) { return; }
		this.pendingInput = this.pendingInput.then(async () => {
			await startup;
			const bytes = new TextEncoder().encode(data);
			let lastWrite = Date.now();
			for (let offset = 0; offset < bytes.length && !this.closed;) {
				const chunk = bytes.subarray(offset, offset + 8192);
				const written = await iphone<number>('terminalWrite', {
					id: this.id, data: encodeBase64(VSBuffer.wrap(chunk))
				});
				if (written > 0) {
					offset += written;
					lastWrite = Date.now();
				} else if (Date.now() - lastWrite > 1500) {
					this.reportError('The Linux terminal input buffer is full.');
					return;
				} else {
					await new Promise(resolve => setTimeout(resolve, 20));
				}
			}
		}).catch(error => this.fail(error));
	}

	setDimensions(columns: number, rows: number): void {
		if (!columns || !rows) { return; }
		const dimensions = { columns, rows };
		this.dimensions = dimensions;
		void this.startup?.then(async () => {
			if (!this.closed && this.dimensions === dimensions) {
				await iphone('terminalResize', { id: this.id, ...dimensions });
			}
		}).catch(error => this.fail(error));
	}

	close(): void {
		if (this.closed) { return; }
		this.closed = true;
		this.output.dispose();
		this.exited.dispose();
		const completion = this.startup?.then(() => iphone('terminalClose', { id: this.id })).catch(() => { });
		this.didClose(completion ?? Promise.resolve());
	}

	private fail(error: unknown): void {
		if (this.closed) { return; }
		this.reportError(error instanceof Error ? error.message : String(error));
		this.exited.fire(1);
		this.close();
	}
}
