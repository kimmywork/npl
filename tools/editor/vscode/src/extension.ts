import * as vscode from "vscode";
import {
  LanguageClient,
  LanguageClientOptions,
  ServerOptions,
} from "vscode-languageclient/node";

let client: LanguageClient | undefined;

export function activate(context: vscode.ExtensionContext): void {
  const config = vscode.workspace.getConfiguration("npl");
  const command = config.get<string>("path", "npl");
  const args = config.get<string[]>("lsp.args", ["lsp"]);

  const serverOptions: ServerOptions = {
    run: { command, args },
    debug: { command, args },
  };

  const clientOptions: LanguageClientOptions = {
    documentSelector: [
      { scheme: "file", language: "npl" },
      { scheme: "untitled", language: "npl" },
    ],
    synchronize: {
      fileEvents: vscode.workspace.createFileSystemWatcher("**/*.{scm,sld,npl}"),
    },
  };

  client = new LanguageClient(
    "npl-lsp",
    "NPL Language Server",
    serverOptions,
    clientOptions
  );

  client.start();
  context.subscriptions.push({
    dispose: () => {
      if (client) {
        void client.stop();
      }
    },
  });
}

export function deactivate(): Thenable<void> | undefined {
  return client ? client.stop() : undefined;
}
