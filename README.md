# Ollama Support for Vim

This plugin adds Copilot-like code completion support to Vim. It uses [Ollama](https://ollama.com) as a backend, which
can run locally and does not require cloud services, thus preserving your privacy.

<p align="center">
<img src="screenshots/VimOllama_256x256.png" alt="Vim-Ollama Logo">
</p>

## Latest News

### Vim-Ollama V1.4.0

**OllamaEdit now supports Skills.** Write a workflow once in a `SKILL.md`
file and OllamaEdit can load it when a task calls for it. For example, put
your team's review checklist in `.skills/code-review/SKILL.md` at the Git
root, or keep personal workflows in `~/.vim/config/skills/`.

Skills and automatic Skill reviews are enabled by default. Workspace Build
sessions can update project Skills without a separate prompt. Global updates
require confirmation by default. To turn off automatic reviews and the
`skill_optimize` tool, set `let g:ollama_enable_self_optimization = v:false`.

Try the bundled Skills for configuring
Vim-Ollama and diagnosing bubblewrap issues, or see `:help vim-ollama-skills`
to write your own. See the [changelog](CHANGELOG.TXT) for all changes.

> [!WARNING]
> Giving OllamaEdit control over project files and tools carries security
> risks, even when sandboxing is enabled.
> Sandboxing reduces the attack surface but does not guarantee safety. Review
> the requested operations and resulting changes before trusting them.
> Don't let it run unsupervised!
>
> For AI-driven builds, configure Vim's `makeprg` to use the documented
> [Secure Build Helper](doc/vim-ollama.txt). It runs Make, CMake, and Cargo
> builds inside bubblewrap. Native Makefile builds can write inside the
> project; CMake and Cargo builds use separate writable output directories.

## Motivation

[Copilot.vim](https://github.com/github/copilot.vim) by Tim Pope is an excellent plugin for both Vim and NeoVim.
However, it is limited to Microsoft's Copilot, a commercial cloud-based AI that requires sending all your data to
Microsoft.

With Ollama and freely available LLMs (e.g., Llama3, Codellama, Deepseek-coder-v2, etc.), you can achieve similar
results without relying on the cloud. While other plugins are available, they typically require NeoVim, which isn't an
alternative for me. I prefer using Vim in the terminal and do not want to switch to NeoVim for various reasons.

## Features

- Intelligent AI-based code completion (aka tab completion)
- Integrated chat support for code reviews and other interactions
- OllamaEdit: AI-assisted code editing based on natural language
  - Edit a selected range or work across the project workspace
  - Inspect files, apply changes, and validate the result with build tools
  - Search the web with `websearch` and retrieve pages with `webfetch`
  - Fix compiler diagnostics automatically with `:OllamaQuickFix`
  - Keep bounded, user-confirmed global Memory and user context in
    `~/.vim/config/MEMORY.md` and `~/.vim/config/USER.md`
  - Discover bundled, global, and project Skills with `find_skill` in either
    mode. Manage global and project Skills with `skill_manage` in workspace Build mode
  - Propose guarded, evidence-backed Skill improvements with
    `skill_optimize`
  - Automatically summarize older turns as estimated context usage grows
  - Delegate read-only project analysis to a subagent with optional input files
   - Allow selected system executables, such as `/usr/bin/glab`, through the
     exact-path `g:ollama_execute_allowlist` setting while retaining sandboxing
   - Allow network access for selected sandboxed executables with the exact-
     path `g:ollama_bwrap_network_allowlist` setting
   - Expose explicitly selected tool configuration or certificate paths
     read-only with `g:ollama_bwrap_readonly_paths`
   - Persist sandbox approvals with the `Permanent` option in
     `~/.vim/config/ollama-sandbox-approvals.json`; execute confirmations can
     save either the exact command or a token-safe smart pattern
- Python venv support for easier installation (NEW in V1.1)
- OpenAI endpoint support for using LMStudio, Open WebUI, or commercial OpenAI services (NEW in 1.2)
- Mistral AI support (NEW in 1.2). If you need to use a cloud service for performance reasons, this is a good choice.
  Mistral AI, headquartered in Paris, France, is designed with European data privacy laws, particularly the General Data
  Protection Regulation (GDPR), at its core.

![Demo](screenshots/game.gif)

## Screencasts

### OllamaEdit

[![OllamaEdit](https://img.youtube.com/vi/LzfpfntZIgk/0.jpg)](https://youtu.be/LzfpfntZIgk)

### Demo of Vim-Ollama 1.0

[![Vim-Ollama Demo](screenshots/vlcsnap-2025-02-09-19h31m08s418.png)](https://www.youtube.com/watch?v=adakWGm1BDs)

### Creating Enum to String Conversion Function Using AI

[![Enum to String Conversion](screenshots/screenshot2.png)](https://www.youtube.com/watch?v=G-ivVUXCKQk)

### Code Review

[![Code Review](screenshots/screenshot3.png)](https://www.youtube.com/watch?v=kLkFr4rbPUo)

### Custom Prompts - Spellcheck Example

[![Custom Prompts](screenshots/screenshot4.png)](https://www.youtube.com/watch?v=aWEQTktv6fs)

## How It Works

The plugin uses Python scripts, e.g., `complete.py` and `chat.py`, to
communicate with Ollama via its REST API. The first script handles code
completion tasks, while the second script is used for interactive chat
conversations. The Vim plugin uses these scripts via I/O redirection to
integrate AI results into Vim.

To allow OllamaEdit to send model-generated URLs and search queries to
external services, set `let g:ollama_enable_web_tools = v:true` (off by default).
`webfetch` accepts public HTTP(S) destinations only. For `websearch`, set
`EXA_API_KEY` or `PARALLEL_API_KEY` to enable the corresponding web search
provider; `OPENCODE_WEBSEARCH_PROVIDER=exa|parallel|keenable` can select one
explicitly (Keenable is only used when selected; `KEENABLE_API_KEY` is optional).

The OllamaEdit prompt shows `[Plan]` or `[Build]`. Press `<Tab>` at the prompt
to switch modes before submitting a request. Plan mode can inspect files,
search the web, read Git history, ask questions, and update the in-memory
TODO list. It cannot edit files or run commands. Build mode enables editing.
Workspace Build mode can also update the optional global Memory and user
context files after Vim confirmation. See `:help vim-ollama-memory` for limits,
exact-match updates, and the `g:ollama_enable_memory` feature gate.
Skills discovery is controlled separately by `g:ollama_enable_skills`; see
`:help vim-ollama-skills` for skill locations and precedence.

You can also use OpenAI-compatible endpoints for completion, chat, and editing.
The official OpenAI service requires an [API key](https://platform.openai.com/api-keys).
Local servers such as LM Studio do not require an OpenAI account.
Remote providers receive the context sent for inference, which can include
source code, project instructions, memory, and tool results. For local-only
work, use local model endpoints and leave web tools disabled.

The plugin now also supports Mistral AI. See [Mistral Quickstart](https://docs.mistral.ai/getting-started/quickstart)
for more information on creating an account and API keys.

> [!NOTE]
> This plugin supports Vim only, not NeoVim! If you're looking for a NeoVim plugin, check out
> [LLM](https://github.com/huggingface/llm.nvim).

## Requirements

> [!NOTE]
> Since V1.1.0, the plugin can create a Python virtual environment and install all dependencies automatically when you
> run the setup wizard. This wizard is started automatically when you use the plugin for the first time. You can also
> use `:Ollama setup` to run it again. This section is kept for users who started with an older version. I recommend
> migrating to the new configuration, though. I might remove this section in the future when the new venv support has
> proven to work well.

- Vim 8.0 or later with `InsertLeavePre` and Python 3 support (`+python3` or `+python3_dynamic`)
- Python 3 with `httpx>=0.23.3`, `requests`, `jinja2`, and `regex>=2022.10.31`
- Optional provider packages: `openai` and `mistralai`

### Debian-based Systems

If you're using a Debian-based distribution, you can install the required library directly:

```sh
sudo apt install python3-httpx python3-jinja2 python3-requests python3-regex
```

When using the built-in venv support of the plugin you should install at least this:

```sh
sudo apt install python3-venv
```

All other dependencies will be installed in Vim-Ollama's venv directory.

### Other Systems

System-wide installation using `pip install` is not recommended; use a virtual environment instead.

You need to run Vim from a shell with this Python environment to make this working.

Example:
```sh
python -m venv $HOME/vim-ollama
source $HOME/vim-ollama/bin/activate
python -m pip install 'httpx>=0.23.3' requests jinja2 'regex>=2022.10.31'
```

Testing: You can test the Python script on the shell to verify that it is working and all requirements are found. The
script should output a completion as shown below:

```sh
$> cd path/to/vim-ollama/python
$> echo -e 'def compute_gcd(x, y): <FILL_IN_HERE>return result' | ./complete.py -u http://localhost:11434 -m qwen2.5-coder:7b
  if x == 0:
    return y
  else:
    return compute_gcd(y % x, x)

def compute_lcm(x, y):
  result = (x * y) / compute_gcd(x, y)
```

## Installation

Install `gergap/vim-ollama` using vim-plug or any other plugin manager.

vim-plug example:
```vim
call plug#begin()
...
Plug 'gergap/vim-ollama'
call plug#end()
```

> [!NOTE]
> You can also install a plugin from a local path. This is useful for development or when installing the plugin without
> Internet access. When using the plugin offline, you also need to ensure all Python requirements are installed.

```vim
call plug#begin()
...
Plug '/path/to/vim-ollama'
call plug#end()
```

## First Run

Since V0.4, the plugin includes a setup wizard that helps you set up your initial configuration. This is especially
useful for new users who are not familiar with Ollama or the different open-source LLMs available.

The plugin will run the wizard automatically if the configuration file `~/.vim/config/ollama.vim` does not yet exist. If
you want to start the wizard again, you can use the command `:Ollama setup` at any time, but be aware that it will
overwrite the configuration file at the end.

![First Use](screenshots/firstuse.gif)

## Configuration

It is recommended to use the file `~/.vim/config/ollama.vim` for configuring Vim-Ollama, but you can also override the
settings in `~/.vimrc` as in previous versions.

Use the command `:Ollama config` to open the Vim-Ollama configuration file.

If you are migrating from previous versions, note that the FIM tokens are not configured anymore in Vim but in the
bundled [JSON config files](python/configs). You can simply remove the old settings from your `.vimrc`. The plugin
should work with the most popular models out-of-the-box.

The most important variables: (see `:help vim-ollama` for more information)

| Variable              | Default                  | Description                            |
|-----------------------|--------------------------|----------------------------------------|
| `g:ollama_host`       | `http://localhost:11434` | The URL of the Ollama server.          |
| `g:ollama_model`      | `qwen2.5-coder:7b`      | The LLM for code completions.         |
| `g:ollama_edit_model` | `qwen3.8:27b`           | The LLM for code editing tasks.       |
| `g:ollama_chat_model` | `gpt-oss:20b`           | The LLM for chat conversations.       |

When adding new unsupported code completion models, you will see an error like `ERROR - Config file .../python/configs/foobar.json not found.`. Simply add this missing file and create a merge request to get it included upstream. Consult the model's documentation to find out the correct tokens.

See `python/configs/README.md` for details on the config file lookup logic.

### Credential Storage

Commercial REST APIs typically require an API key for authentication. While you can store these keys as environment
variables, a more secure approach is to use a password manager. The plugin supports **[UNIX password manager
(`pass`)](https://www.passwordstore.org)**, a command-line tool that encrypts passwords using **PGP**. Under the hood,
`pass` relies on **GnuPG**, which can securely store **RSA/ECC private keys** on **OpenPGP-compatible smartcards**
(e.g., **YubiKey** or **NitroKey**). Instead of hardcoding API keys in environment variables, you can configure the
plugin to fetch them from your password store. Simply specify the credential name in the plugin’s configuration file,
and it will automatically retrieve the corresponding API key when needed.

**Example Configuration:**

```vim
" Mistral API key credential name
let g:ollama_mistral_credentialname = 'api-keys/mistral-key'
" OpenAI API key credential name
let g:ollama_openai_credentialname = 'api-keys/openai-key'
```

### OpenAI Configuration

The `openai` provider supports OpenAI-compatible endpoints, which can be the commercial OpenAI REST API or other
compatible endpoints like LMStudio or Open WebUI.

You need to configure either the `openai` or `openai_legacy` provider for the tab completion. For chat and edit tasks,
only `openai` works.

Note that the standard OpenAI endpoint does not support fill-in-the-middle (FIM) for code completion. This is only
supported by the legacy endpoint.

| Endpoint               | Description                                        | Provider              | FIM Support |
| ---------------------- | -------------------------------------------------- | ---------------       | ---         |
| /v1/completions        | Legacy endpoint. Not supported by GPT-4 and GPT-5. | openai_legacy         | Yes         |
| /v1/chat/completions   | Endpoint for newer models.                         | openai                | No          |
| /v1/models             | For listing models.                                | openai, openai_legacy | -           |

**Environment Setup:**
Ensure that the environment variable `OPENAI_API_KEY` is correctly configured or the credential name is set in the
plugin configuration.

**Configuring Vim-Ollama:**
1. Open the Vim-Ollama configuration file using the command:
```vim
:Ollama config
```

2. Add the following configuration to switch to the OpenAI backend:
```vim
" OpenAI example configuration
let g:ollama_openai_credentialname = 'api-keys/openai-key'
let g:ollama_model_provider = 'openai_legacy'
let g:ollama_model = 'gpt-3.5-turbo-instruct'
let g:ollama_chat_provider = 'openai'
let g:ollama_chat_model = 'gpt-4.1-mini'
let g:ollama_edit_provider = 'openai'
let g:ollama_edit_model = 'gpt-4.1-mini'
```

3. Ensure that the `openai` package is installed in your Python environment. Run the following command to update your
   Python environment:
```vim
:Ollama pipinstall
```

### OpenAI/LMStudio Configuration

Configuring an own OpenAI-compatible endpoint like LMStudio works similarly to the official OpenAI endpoint but without
an API key. The `g:ollama_openai_baseurl` variable is used to configure a different base URL, which is
`http://<hostname>:<port>/v1` for LMStudio.

```vim
" LMStudio example configuration
let g:ollama_openai_baseurl = 'http://localhost:1234/v1' " Use local OpenAI endpoint
let g:ollama_model_provider = 'openai_legacy'
let g:ollama_model = 'codegemma-2b'
let g:ollama_chat_provider = 'openai'
let g:ollama_chat_model = 'gpt-oss'
let g:ollama_edit_provider = 'openai'
let g:ollama_edit_model = 'gpt-oss'
```

### Mistral API Configuration

Mistral also supports an OpenAI endpoint and can be used with the `openai` provider, but the legacy OpenAI endpoint is
not supported. Instead, using the `mistral` provider is the preferred way to use Mistral for code completion. Use the
`openai` backend for chat and edit tasks.

**Environment Setup:**
Ensure that the environment variable `MISTRAL_API_KEY` and/or `OPENAI_API_KEY` is correctly configured or the credential
name is set in the plugin configuration.

**Configuring Vim-Ollama:**
1. Open the Vim-Ollama configuration file using the command:
```vim
:Ollama config
```
2. Add the following configuration to switch to the Mistral backend for tab completion and the OpenAI backend for chat
   and edit tasks.

```vim
" Mistral example configuration
" Use mistral for tab completion
let g:ollama_mistral_credentialname = 'api-keys/mistral-key'
let g:ollama_model_provider = 'mistral'
let g:ollama_model = 'codestral-2501'
" Use OpenAI for chat and edit
let g:ollama_openai_credentialname = 'api-keys/mistral-key'
let g:ollama_openai_baseurl = 'https://api.mistral.ai/v1'
let g:ollama_chat_provider = 'openai'
let g:ollama_chat_model = 'codestral-2501'
let g:ollama_edit_provider = 'openai'
let g:ollama_edit_model = 'codestral-2501'
```

## Usage

Simply start coding. The completions will appear as "ghost text" and can be accepted by pressing `<tab>`. To ignore
them, just continue typing or press `<C-]>` to dismiss the suggestion.

You can also accept just one line using `<M-Right>` (Alt-Right) or one word using `<M-C-Right>` (Alt-Ctrl-Right) if you
don't want to use the complete suggestion.

For Ollama completions, set `let g:ollama_completion_candidates = 3` to request alternatives.
Use `<M-Down>` and `<M-Up>` to cycle through them.

To disable the default mappings, use `:Ollama config` and change `g:ollama_no_maps` and/or `g:ollama_no_tab_map`.

See `:help vim-ollama` for more information.

## Disclaimer

This project is a hobby project developed in my spare time.

It is provided "as is", without warranty of any kind. There is no guarantee of security updates, maintenance, or support. Use it at your own risk.
