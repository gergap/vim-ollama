" SPDX-License-Identifier: GPL-3.0-or-later
" SPDX-CopyrightText: 2025 Gerhard Gappmeier <gappy1502@gmx.net>
" Set up omni-completion for Ollama config file

" Default list
let s:model_list = ['qwen2.5-coder:7b', 'qwen3.8:27b', 'gpt-oss:20b']
let s:new_models = []
let s:fetched = 0

" Help text for balloon expression
let s:help_text = {
\ 'ollama_use_venv': 'Use Python virtual environment',
\ 'ollama_host': 'Ollama API host URL (default=http://localhost:11434).',
\ 'ollama_ollama_credentialname': 'Credential name to lookup the Ollama API key in password store',
\ 'ollama_mistral_baseurl': 'Mistral base URL (default='', which uses the official Mistral API).',
\ 'ollama_mistral_credentialname': 'Credential name to lookup the Mistral API key in password store',
\ 'ollama_openai_baseurl': 'OpenAI base URL (default='', which uses the official OpenAI API).',
\ 'ollama_openai_credentialname': 'Credential name to lookup OpenAI API key in password store',
\ 'ollama_model_provider': 'Provider for code completions: "ollama", "mistral", "openai" or "openai_legacy".',
\ 'ollama_model': 'Default model for <tab> completions.',
\ 'ollama_model_options': 'Options for model customization.',
\ 'ollama_completion_candidates': 'Number of Ollama FIM completion alternatives.',
\ 'ollama_context_lines': 'Number of context lines to consider (default=10).',
\ 'ollama_debounce_time': 'Debounce time for completions in [ms] (default=500).',
\ 'ollama_completion_allowlist_filetype':
\     'Only run compltion for these filetypes (default=[]).',
\ 'ollama_completion_denylist_filetype':
\     'Do not run compltion for these filetypes (default=[]).',
\ 'ollama_chat_provider': 'Provider for code conversations: "ollama" or "openai".',
\ 'ollama_chat_model': 'Model used for chat interactions.',
\ 'ollama_chat_systemprompt': 'System prompt for chat context.',
\ 'ollama_chat_options': 'Chat model customization options.',
\ 'ollama_chat_timeout': 'Timeout for chat responses in seconds (default=10).',
\ 'ollama_edit_provider': 'Provider for edit tasks: "ollama" or "openai".',
\ 'ollama_edit_model': 'Model used for text editing.',
\ 'ollama_edit_options': 'Options for edit model.',
\ 'ollama_edit_prompt_history_limit': 'Maximum number of persistent OllamaEdit prompts (default=50).',
\ 'ollama_use_agents_md_file': 'Use AGENTS.md project instructions for OllamaEdit (default=v:true).',
\ 'ollama_use_claude_md_file': 'Use CLAUDE.md project instructions for OllamaEdit (default=v:true).',
\ 'ollama_enable_web_tools': 'Allow model-generated web fetches and search queries (default=v:false).',
\ 'ollama_enable_memory': 'Enable global Memory/USER.md context (default=v:true).',
\ 'ollama_enable_skills': 'Enable Skills discovery (default=v:true).',
\ 'ollama_enable_self_optimization': 'Enable guarded Skill self-optimization (default=v:true).',
\ 'ollama_self_optimization_review_interval': 'Tool iterations between automatic Skill reviews (default=15).',
\ 'ollama_self_optimization_autoconfirm': 'Automatically confirm self-optimization Skill writes (default=v:false).',
\ 'ollama_enable_autocompact': 'Enable automatic bounded context compaction (default=v:true).',
\ 'ollama_enable_subagents': 'Enable bounded read-only subagent analysis (default=v:true).',
\ 'ollama_autocompact_threshold': 'Compact when the usable context reaches this fraction (default=0.8).',
\ 'ollama_autocompact_summary_max_chars': 'Maximum generated compaction summary size (default=4000).',
\ 'ollama_autocompact_context_limit': 'Context window size for OpenAI-compatible providers (default=32768).',
\ 'ollama_quickfix_checkers': 'Checker commands by filetype for OllamaQuickFix.',
\ 'ollama_cargo_errorformat': 'Errorformat for Cargo builds run with scripts/mk.',
\ 'ollama_show_llm_request': 'Show complete LLM requests in folded diagnostics.',
\ 'ollama_edit_show_thinking': 'Show streamed OllamaEdit thinking progress (default=v:false).',
\ 'ollama_edit_reasoning_effort': 'Reasoning effort for edit requests: low, medium, high, or empty for existing behavior.',
\ 'ollama_edit_max_operations': 'Maximum tool calls allowed in one edit request.',
\ 'ollama_extract_max_size': 'Maximum uncompressed archive extraction size in bytes.',
\ 'ollama_bwrap_enabled': 'Run external tool calls inside bubblewrap.',
\ 'ollama_bwrap_command': 'Bubblewrap executable used for sandboxed tools.',
\ 'ollama_bwrap_network': 'Allow network access inside bubblewrap.',
\ 'ollama_bwrap_network_allowlist': 'Absolute executable paths allowed network access inside bubblewrap (default=[]).',
\ 'ollama_bwrap_readonly_paths': 'Absolute files or directories to expose read-only inside bubblewrap (default=[]).',
\ 'ollama_bwrap_confirm': 'Confirm sandboxed tool launches; Permanent approvals are stored in ~/.vim/config.',
\ 'ollama_bwrap_execute_allow_project_write': 'Allow sandboxed execute to write project files.',
\ 'ollama_execute_allowlist': 'Absolute executable paths allowed for system execute calls (default=[]).',
\ 'ollama_execute_allow_project_executables': 'Allow execute to run executables that resolve below the current project directory (default=v:false).',
\ 'ollama_stop_on_error': 'Stop OllamaEdit immediately after a tool error (default=v:false).',
\ 'ollama_nothinking': 'Disable thinking output of reasoning models (default=v:false)',
\ 'ollama_debug': 'Enable debug logging (0=Off, 1=Errors, 2=Warnings, 3=Info, 4=Debug, default=0).',
\ 'ollama_logfile': 'Logfile path for debugging.',
\ 'ollama_review_logfile': 'Review-specific logfile path.',
\ 'ollama_no_maps': 'Disable default mappings for Ollama plugs (default=0).',
\ 'ollama_enabled': 'Enable or disable Ollama integration.'
\ }

" Retrieves the list of installed Ollama models asynchronously
function! ollama#config#FetchModels(type) abort
    if (s:fetched)
        return
    endif
    let s:fetched = 1
    let s:new_models = []

    " Construct the shell command to call list_models.py with the provided URL
    let l:script_path = printf('%s/python/list_models.py', g:ollama_plugin_dir)
    let l:baseurl = g:ollama_host
    if a:type == 'model'
        let l:provider = g:ollama_model_provider
        if g:ollama_model_provider =~ '^openai'
            let l:baseurl = g:ollama_openai_baseurl
        endif
        if g:ollama_model_provider =='mistral'
            let l:baseurl = g:ollama_mistral_baseurl
        endif
    elseif a:type =='chat_model'
        let l:provider = g:ollama_chat_provider
        if g:ollama_chat_provider =='openai'
            let l:baseurl = g:ollama_openai_baseurl
        endif
    elseif a:type =='edit_model'
        let l:provider = g:ollama_edit_provider
        if g:ollama_edit_provider =='openai'
            let l:baseurl = g:ollama_openai_baseurl
        endif
    else
        echomsg 'Error fetching models: unknown type='..a:type
        return
    endif
    " Convert plugin debug level to python logger levels
    let l:log_level = ollama#logger#PythonLogLevel(g:ollama_debug)

    echo "baseurl="..l:baseurl
    let l:command = [ g:ollama_python_interpreter, l:script_path, '-u', l:baseurl, '-p', l:provider, '-l', l:log_level]
    " Add optional credentialname for looking up the API key
    if l:provider =~ '^openai'
        if g:ollama_openai_credentialname != ''
            " add credentialname option for OpenAI
            let l:command += [ '-k', g:ollama_openai_credentialname ]
        endif
    elseif l:provider == 'mistral'
        if g:ollama_mistral_credentialname != ''
            " add credentialname option for Mistral
            let l:command += [ '-k', g:ollama_mistral_credentialname ]
        endif
    elseif l:provider == 'ollama'
        if g:ollama_ollama_credentialname != ''
            " add credentialname option for Ollama
            let l:command += [ '-k', g:ollama_ollama_credentialname ]
        endif
    endif

    " Define the callback for when the job finishes
    let l:job_options = {
                \ 'out_cb': function('ollama#config#HandleJobOutput'),
                \ 'err_cb': function('ollama#config#HandleJobError'),
                \ 'exit_cb': function('ollama#config#HandleJobExit'),
                \ }

    " Start the asynchronous job
    call job_start(l:command, l:job_options)
endfunction

" Handles the output of the async job
function! ollama#config#HandleJobOutput(channel, msg) abort
    if empty(a:msg)
        return
    endif

    " append models to list
    call extend(s:new_models, split(a:msg, '\n'))
    " filter duplicates and sort alphabetically
    let s:new_models = sort(uniq(s:new_models))
endfunction

" Handles errors from the async job
function! ollama#config#HandleJobError(channel, msg) abort
    if !empty(a:msg)
        echoerr "Error: " .. a:msg
    endif
endfunction

function! ollama#config#HandleJobExit(channel, status) abort
    if a:status == 0
        let s:model_list = s:new_models
        " update popup list
        call feedkeys("\<C-x>\<C-o>")
    else
        let s:fetched = 0
    endif
endfunction

" Function to get available model names (dummy example, replace with your function)
function! OllamaModelNames()
    return s:model_list
endfunction

" Function to get variable names starting with g:ollama_
function! OllamaVariableNames()
    return keys(s:help_text)
endfunction

function! ollama#config#OmniComplete(findstart, base)
    let line = getline('.')
    let col = col('.') - 1

    if a:findstart
        " Find the start position for completion
        " Case 1: Inside quotes for model name completion
        if line =~# '\v(ollama_model|ollama_chat_model|ollama_edit_model)\s*\=\s*'''
            let pos = matchstrpos(line, '=\s*''\zs[^'']')[1]
            return pos

        " Case 2: Completing variable names starting with g:
        elseif line =~# '\vg:[a-zA-Z0-9_]*$'
            return matchstrpos(line, '\vg:\zs[a-zA-Z0-9_]*$')[1]

        else
            return -2  " Not supported context
        endif
    else
        " Provide completion options
        " Case 1: Completing model names
        if line =~# '\v(ollama_model|ollama_chat_model|ollama_edit_model)\s*\=\s*'''
            return OllamaModelNames()

        " Case 2: Completing variable names
        elseif line =~# '\vg:[a-zA-Z0-9_]*$'
            return OllamaVariableNames()

        else
            return []  " Empty completion
        endif
    endif
endfunction

function ollama#config#TriggerModelCompletion()
    let line = getline('.')
    if line =~# '\v(ollama_(model|chat_model|edit_model))\s*\=\s*$'
        " Capture the type (model/chat_model/edit_model)
        let l:type = matchlist(line, '\vollama_(model|chat_model|edit_model)')[1]
        echo 'type='..l:type
        " Pass it to FetchModels
        call ollama#config#FetchModels(l:type)
        return "'\<C-X>\<C-O>"
    else
        return "'"
    endif
endfunction

function! ollama#config#SetupHelp() abort
    " Check if balloon evaluation is supported
    if has('balloon_eval')
        setlocal balloonexpr=ollama#config#ShowHelp()
        setlocal ballooneval
        setlocal balloonevalterm
    endif
endfunction

function! ollama#config#ShowHelp() abort
    " Get the word under the mouse cursor if available, otherwise use the cursor position
    let l:word = (exists('v:beval_text') && !empty(v:beval_text)) ? v:beval_text : expand('<cword>')

    " Check if it's a relevant config variable
    if has_key(s:help_text, l:word)
        return s:help_text[l:word]
    else
        return ''
    endif
endfunction

" vim: filetype=vim
