import { DisposableStore, toDisposable } from '../../base/common/lifecycle.js';
import { URI } from '../../base/common/uri.js';
import { DefinitionProvider, LocationLink } from '../../editor/common/languages.js';
import { ILanguageFeaturesService } from '../../editor/common/services/languageFeatures.js';
import { IModelService } from '../../editor/common/services/model.js';
import { IFileService } from '../../platform/files/common/files.js';
import { ServicesAccessor } from '../../platform/instantiation/common/instantiation.js';

interface DefinitionResult {
	path: string;
	start: { line: number; character: number };
	end: { line: number; character: number };
}

export function registerLocalDefinitions(accessor: ServicesAccessor) {
	const registry = accessor.get(ILanguageFeaturesService).definitionProvider;
	const files = accessor.get(IFileService);
	const models = accessor.get(IModelService);
	const store = new DisposableStore();
	const limit = 512 * 1024;
	const pending = new Map<number, { uri: URI; finish: (results?: DefinitionResult[]) => void }>();
	let worker: Worker | undefined;
	let requestID = 0;

	function stop() {
		worker?.terminate();
		worker = undefined;
		for (const request of pending.values()) { request.finish(); }
	}
	store.add(toDisposable(stop));

	function start() {
		const current = new Worker(new URL('definition-worker.js', location.href));
		current.onerror = stop;
		current.onmessage = async ({ data }) => {
			const request = pending.get(data.id);
			if (data.kind === 'result') {
				request?.finish(data.results);
				return;
			}
			let contents: string | undefined;
			if (request && data.path.startsWith('/' + request.uri.path.split('/')[1] + '/')) {
				const uri = request.uri.with({ path: data.path });
				try {
					contents = models.getModel(uri)?.getValue() ?? (await files.readFile(uri, { limits: { size: limit } })).value.toString();
				} catch { /* A module can be absent from the working tree or commit. */ }
			}
			current.postMessage({ kind: 'file', readID: data.readID, contents });
		};
		return current;
	}

	const provider: DefinitionProvider = {
		async provideDefinition(model, position, token) {
			if (token.isCancellationRequested || model.getValueLength() > limit || !model.getWordAtPosition(position) ||
				registry.all(model).some(other => other !== provider)) { return undefined; }
			const source = model.uri;
			const id = ++requestID;
			const current = worker ??= start();
			const results = await new Promise<DefinitionResult[] | undefined>(resolve => {
				const cancellation = token.onCancellationRequested(() => pending.get(id)?.finish());
				pending.set(id, { uri: source, finish: values => {
					pending.delete(id);
					cancellation.dispose();
					resolve(values);
				} });
				current.postMessage({ kind: 'definition', id, path: source.path, text: model.getValue(), offset: model.getOffsetAt(position) });
			});
			return results?.map(({ path, start, end }): LocationLink => ({
				uri: source.with({ path }),
				range: { startLineNumber: start.line + 1, startColumn: start.character + 1, endLineNumber: end.line + 1, endColumn: end.character + 1 }
			}));
		}
	};
	const languages = ['javascript', 'javascriptreact', 'typescript', 'typescriptreact'];
	store.add(registry.register(languages.flatMap(language => ['iphone', 'iphone-head'].map(scheme => ({ language, scheme, isBuiltin: true }))), provider));
	return store;
}
