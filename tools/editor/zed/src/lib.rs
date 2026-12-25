use zed_extension_api as zed;

struct NplExtension;

impl zed::Extension for NplExtension {
    fn new() -> Self {
        Self
    }

    fn language_server_command(
        &mut self,
        _language_server_id: &zed::LanguageServerId,
        worktree: &zed::Worktree,
    ) -> zed::Result<zed::Command> {
        let binary = worktree
            .which("npl")
            .ok_or_else(|| "npl binary not found in PATH; install NPL toolchain first".to_string())?;
        Ok(zed::Command {
            command: binary,
            args: vec!["lsp".to_string()],
            env: worktree.shell_env(),
        })
    }
}

zed::register_extension!(NplExtension);
