/* global ts */
importScripts('typescript.js');

const reads = new Map();
let nextRead = 0;

function read(id, path) {
    const readID = ++nextRead;
    return new Promise(resolve => {
        reads.set(readID, resolve);
        postMessage({ kind: 'read', id, readID, path });
    });
}

async function definitions({ id, path, text, offset }) {
    const sources = new Map([[path, text]]);
    const root = '/' + path.split('/')[1] + '/';
    const searched = new Set();
    let remaining = 96;
    let budget = 2 * 1024 * 1024 - text.length;
    for (const [file, contents] of sources) {
        for (const { fileName } of ts.preProcessFile(contents, true, true).importedFiles) {
            if (!fileName.startsWith('./') && !fileName.startsWith('../')) { continue; }
            const base = ts.resolvePath(ts.getDirectoryPath(file), fileName);
            if (!base.startsWith(root) || searched.has(base)) { continue; }
            searched.add(base);
            const extensions = /\.mjs$/.test(base) ? ['.mts', '.mjs'] : /\.cjs$/.test(base) ? ['.cts', '.cjs'] :
                ['.ts', '.tsx', '.d.ts', '.js', '.jsx'];
            const prefix = base.replace(/\.(?:[mc]js|jsx)$/, '');
            const candidates = [...new Set([base, ...extensions.map(ext => prefix + ext), ...extensions.map(ext => base + '/index' + ext)])];
            for (const candidate of candidates) {
                if (remaining-- <= 0 || budget <= 0 || sources.has(candidate)) { break; }
                const imported = await read(id, candidate);
                if (imported !== undefined && imported.length <= budget) {
                    sources.set(candidate, imported);
                    budget -= imported.length;
                    break;
                }
            }
        }
    }

    const service = ts.createLanguageService({
        getCompilationSettings: () => ({ allowJs: true, noLib: true, module: ts.ModuleKind.ESNext,
            moduleResolution: ts.ModuleResolutionKind.Bundler, target: ts.ScriptTarget.ESNext, jsx: ts.JsxEmit.Preserve }),
        getScriptFileNames: () => [...sources.keys()],
        getScriptVersion: () => '0',
        getScriptSnapshot: filename => sources.has(filename) ? ts.ScriptSnapshot.fromString(sources.get(filename)) : undefined,
        getCurrentDirectory: () => root,
        getDefaultLibFileName: () => '',
        fileExists: filename => sources.has(filename),
        readFile: filename => sources.get(filename),
        useCaseSensitiveFileNames: () => true
    });
    try {
        const program = service.getProgram();
        return (service.getDefinitionAtPosition(path, offset) ?? []).flatMap(({ fileName, textSpan }) => {
            const source = program?.getSourceFile(fileName);
            if (!source) { return []; }
            return [{ path: fileName, start: source.getLineAndCharacterOfPosition(textSpan.start),
                end: source.getLineAndCharacterOfPosition(textSpan.start + textSpan.length) }];
        });
    } finally {
        service.dispose();
    }
}

self.onmessage = async ({ data }) => {
    if (data.kind === 'file') {
        reads.get(data.readID)?.(data.contents);
        reads.delete(data.readID);
        return;
    }
    try {
        postMessage({ kind: 'result', id: data.id, results: await definitions(data) });
    } catch {
        postMessage({ kind: 'result', id: data.id, results: [] });
    }
};
