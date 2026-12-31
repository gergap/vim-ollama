" plugin/ollama.vim
" SPDX-License-Identifier: GPL-3.0-or-later
" SPDX-CopyrightText: 2024 Gerhard Gappmeier <gappy1502@gmx.net>
if exists('g:loaded_ollama')
    finish
endif
let g:loaded_ollama = 1

if v:version < 800 || !exists('##InsertLeavePre')
    let g:ollama_enabled = 0
    echom "warning: your Vim version is too old. Vim-ollama is disabled."
    finish
endif

if has('nvim')
    let g:ollama_enabled = 0
    echom "warning: This plugin does not support NeoVim. Vim-ollama is disabled."
    finish
endif

if has('python3') || has('python3_dynamic')
    " Use system's python3 by default (can be changed by venv)
    let g:ollama_python_interpreter = 'python3'
else
    let g:ollama_enabled = 0
    echom "warning: your Vim version does not support python3. Vim-ollama is disabled."
    finish
endif

if has('win32') && $PYTHONUTF8 ==# ''
    let g:ollama_enabled = 0
    echom "warning: PYTHONUTF8=1 is required on Windows. Vim-ollama is disabled."
    finish
endif

" Default settings
if !exists('g:ollama_enabled')
    let g:ollama_enabled = 1
endif
if !exists('g:ollama_no_maps')
    let g:ollama_no_maps = 0
endif
if !exists('g:ollama_use_venv')
    " Off for backwards compatibility
    " The setup wizard will create a config where this is enabled by default.
    let g:ollama_use_venv = 0
endif
if !exists('g:ollama_host')
    let g:ollama_host = 'http://localhost:11434'
else
    " strip any trailing slash from the URL
    let g:ollama_host = substitute(g:ollama_host, '/$', '', '')
endif
if !exists('g:ollama_mistral_baseurl')
    " Use official Mistral endpoint by default
    let g:ollama_mistral_baseurl = ''
endif
if !exists('g:ollama_mistral_credentialname')
    " UNIX Pass credential name to lookup API key for Mistral service
    let g:ollama_mistral_credentialname = ''
endif
if !exists('g:ollama_openai_baseurl')
    " Use official OpenAI endpoint by default
    let g:ollama_openai_baseurl = ''
endif
if !exists('g:ollama_openai_credentialname')
    " UNIX Pass credential name to lookup API key for OpenAI service
    let g:ollama_openai_credentialname = ''
endif
if !exists('g:ollama_ollama_credentialname')
    " UNIX Pass credential name to lookup API key for Ollama service
    let g:ollama_ollama_credentialname = ''
endif
" Tab completion specific settings
if !exists('g:ollama_debounce_time')
    let g:ollama_debounce_time = 500
endif
if !exists('g:ollama_completion_allowlist_filetype')
  let g:ollama_completion_allowlist_filetype = []
endif
if !exists('g:ollama_completion_denylist_filetype')
  let g:ollama_completion_denylist_filetype = []
endif
if !exists('g:ollama_context_lines')
    let g:ollama_context_lines = 30
endif
if !exists('g:ollama_model_provider')
    " Provider for code completions: 'ollama' or 'openai'
    let g:ollama_model_provider = 'ollama'
endif
if !exists('g:ollama_model')
    " default code completion model
    let g:ollama_model = 'qwen2.5-coder:7b'
endif
if !exists('g:ollama_model_options')
    " default model options for code completion
    " Predict less -> faster response time
    let g:ollama_model_options = {
                \ 'temperature': 0,
                \ 'top_p': 0.95,
                \ 'num_predict': 128,
                \ 'num_ctx': 8192,
                \ 'keep_alive': 300
                \ }
endif
if !exists('g:ollama_completion_candidates')
    " Number of alternatives requested for Ollama FIM completions.
    let g:ollama_completion_candidates = 1
endif
" Chat specific settings
if !exists('g:ollama_chat_provider')
    " Provider for chat models: 'ollama' or 'openai'
    let g:ollama_chat_provider = 'ollama'
endif
if !exists('g:ollama_chat_model')
    " default chat model
    let g:ollama_chat_model = 'gpt-oss:20b'
endif
if !exists('g:ollama_chat_systemprompt')
    " empty means no system prompt, we use th built-in one
    let g:ollama_chat_systemprompt = ''
endif
if !exists('g:ollama_chat_options')
    " default model options for chats
    " we need more prediction for larger tasks
    let g:ollama_chat_options = {
                \ 'temperature': 0.2,
                \ 'top_p': 0.95
                \ }
endif
if !exists('g:ollama_chat_timeout')
    let g:ollama_chat_timeout = 10
endif
if !exists('g:ollama_nothinking')
    let g:ollama_nothinking = v:false
endif
" Code edit specific settings
if !exists('g:ollama_edit_provider')
    " Provider for edit models: 'ollama' or 'openai'
    let g:ollama_edit_provider = 'ollama'
endif
if !exists('g:ollama_edit_model')
    " default edit model
    let g:ollama_edit_model = 'qwen3.8:27b'
endif
if !exists('g:ollama_edit_options')
    " default model options for code editing tasks
    " we need more prediction for larger tasks
    let g:ollama_edit_options = {
                \ 'temperature': 0,
                \ 'top_p': 0.95,
                \ 'num_predict': 4096,
                \ 'num_ctx': 65536,
                \ 'keep_alive': 1800,
                \ }
endif
if !exists('g:ollama_edit_instructions')
    let g:ollama_edit_instructions = ''
endif
if !exists('g:ollama_use_agents_md_file')
    let g:ollama_use_agents_md_file = v:true
endif
if !exists('g:ollama_use_claude_md_file')
    let g:ollama_use_claude_md_file = v:true
endif
if !exists('g:ollama_show_llm_request')
    let g:ollama_show_llm_request = v:false
endif
if !exists('g:ollama_edit_show_thinking')
    let g:ollama_edit_show_thinking = v:false
endif
if !exists('g:ollama_edit_reasoning_effort')
    let g:ollama_edit_reasoning_effort = ''
endif
if !exists('g:ollama_edit_max_operations')
    let g:ollama_edit_max_operations = 64
endif
if !exists('g:ollama_edit_prompt_history_limit')
    let g:ollama_edit_prompt_history_limit = 50
endif
if !exists('g:ollama_edit_mode')
    let g:ollama_edit_mode = 'build'
endif
if !exists('g:ollama_enable_web_tools')
    let g:ollama_enable_web_tools = v:false
endif
if !exists('g:ollama_enable_memory')
    let g:ollama_enable_memory = v:true
endif
if !exists('g:ollama_enable_skills')
    let g:ollama_enable_skills = v:true
endif
if !exists('g:ollama_enable_self_optimization')
    let g:ollama_enable_self_optimization = v:true
endif
if !exists('g:ollama_self_optimization_review_interval')
    let g:ollama_self_optimization_review_interval = 15
endif
if !exists('g:ollama_self_optimization_autoconfirm')
    let g:ollama_self_optimization_autoconfirm = v:false
endif
if !exists('g:ollama_enable_autocompact')
    let g:ollama_enable_autocompact = v:true
endif
if !exists('g:ollama_enable_subagents')
    let g:ollama_enable_subagents = v:true
endif
if !exists('g:ollama_autocompact_threshold')
    let g:ollama_autocompact_threshold = 0.8
endif
if !exists('g:ollama_autocompact_summary_max_chars')
    let g:ollama_autocompact_summary_max_chars = 4000
endif
if !exists('g:ollama_autocompact_context_limit')
    let g:ollama_autocompact_context_limit = 32768
endif
if !exists('g:ollama_context_status')
    let g:ollama_context_status = ''
endif
if !exists('g:ollama_context_used_tokens')
    let g:ollama_context_used_tokens = -1
endif
if !exists('g:ollama_context_limit_tokens')
    let g:ollama_context_limit_tokens = -1
endif
if !exists('g:ollama_context_percentage')
    let g:ollama_context_percentage = -1
endif
if !exists('g:ollama_task_topic')
    let g:ollama_task_topic = ''
endif

function! s:RegisterAirlineContext() abort
    if !exists('*airline#parts#define_function')
        return
    endif
    call airline#parts#define_function('ollama_context', 'ollama#edit#ContextStatus')
    call airline#parts#define_function('ollama_context_budget', 'ollama#edit#ContextBudgetStatus')
    call airline#parts#define_function('ollama_context_progress', 'ollama#edit#ContextProgressStatus')
    call airline#parts#define_function('ollama_task_topic', 'ollama#edit#TaskTopicStatus')
    if exists('*airline#update_statusline')
        call airline#update_statusline()
    endif
endfunction

call s:RegisterAirlineContext()
augroup OllamaAirlineContext
    autocmd!
    autocmd VimEnter * call <SID>RegisterAirlineContext()
augroup END

if !exists('g:ollama_extract_max_size')
    let g:ollama_extract_max_size = 100 * 1024 * 1024
endif
if !exists('g:ollama_quickfix_checkers')
    let g:ollama_quickfix_checkers = {
                \ 'python': {'command': ['ruff', 'check', '{path}'], 'errorformat': '%f:%l:%c: %m'},
                \ }
endif
if !exists('g:ollama_cargo_errorformat')
    let g:ollama_cargo_errorformat = join([
                \ '%-G',
                \ '%-Gerror: aborting %.%#',
                \ '%-Gerror: could not compile %.%#',
                \ '%Eerror[E%n]: %m',
                \ '%Eerror: %m',
                \ '%Wwarning[E%n]: %m',
                \ '%Wwarning: %m',
                \ '%Inote: %m',
                \ '%C\ %#-->\ %f:%l:%c%.%#',
                \ '%C\ %#-->\ %f:%l%.%#',
                \ '%-G%.%#',
                \ ], ',')
endif
if !exists('g:ollama_stop_on_error')
    let g:ollama_stop_on_error = v:false
endif
if !exists('g:ollama_bwrap_enabled')
    let g:ollama_bwrap_enabled = has('unix') && executable('bwrap')
endif
if !exists('g:ollama_bwrap_command')
    let g:ollama_bwrap_command = 'bwrap'
endif
if !exists('g:ollama_bwrap_network')
    let g:ollama_bwrap_network = v:false
endif
if !exists('g:ollama_bwrap_network_allowlist')
    let g:ollama_bwrap_network_allowlist = []
endif
if !exists('g:ollama_bwrap_readonly_paths')
    let g:ollama_bwrap_readonly_paths = []
endif
if !exists('g:ollama_bwrap_confirm')
    let g:ollama_bwrap_confirm = v:true
endif
if !exists('g:ollama_bwrap_execute_allow_project_write')
    let g:ollama_bwrap_execute_allow_project_write = v:false
endif
if !exists('g:ollama_execute_allowlist')
    let g:ollama_execute_allowlist = []
endif
if !exists('g:ollama_execute_allow_project_executables')
    let g:ollama_execute_allow_project_executables = v:false
endif
if !exists('g:ollama_split_vertically')
    let g:ollama_split_vertically = 1
endif

" Defines the color scheme for ollama suggestions
function! s:ColorScheme() abort
    if &t_Co == 256
        hi def OllamaSuggestion guifg=#808080 ctermfg=244
    else
        hi def OllamaSuggestion guifg=#808080 ctermfg=12
    endif
    hi def link OllamaAnnotation MoreMsg
    hi def OllamaThinking term=italic cterm=italic gui=italic ctermfg=Gray guifg=#808080
    hi def OllamaEditSpinner ctermfg=4 guifg=#5fafff
    hi def OllamaEditCheckmark ctermfg=2 guifg=#5fd787
    hi def OllamaEditCross ctermfg=1 guifg=#ff5f5f
    hi def OllamaPlanPrompt ctermfg=33 guifg=#5fafff
    hi def OllamaBuildPrompt ctermfg=166 guifg=#ff8c00

endfunction

function! s:HandleTabCompletion() abort
    if &buftype == 'prompt'
        " ignore tab in chat buffer
        return "\<Tab>"
    endif
    let suggestion = ollama#InsertSuggestion()
    if suggestion != '\t'
        " AI suggestion was inserted
        return ''
    endif

    " fallback to default tab completion if no suggestion was inserted
    if exists('g:ollama_original_tab_mapping') && !empty(g:ollama_original_tab_mapping)
        call ollama#logger#Info("Forward <tab> to original mapping: ". string(g:ollama_original_tab_mapping))
        if g:ollama_original_tab_mapping.rhs =~# '^<Plug>'
            call ollama#logger#Info("<tab> feedkeys")
            call feedkeys("\<Plug>" .. matchstr(g:ollama_original_tab_mapping.rhs, '^<Plug>\zs.*'), 'm')
            return ''
        endif
        " If no completion and there is an original <Tab> mapping, execute it
        if g:ollama_original_tab_mapping.expr
            " rhs is an expression
            call ollama#logger#Info("<tab> expression")
            return "\<C-R>=" .. g:ollama_original_tab_mapping.rhs .. "\<CR>"
        else
            " rhs is a string
            call ollama#logger#Info("<tab> string")
            let tab_fallback = substitute(json_encode(g:ollama_original_tab_mapping.rhs), '<', '\\<', 'g')
            return eval(tab_fallback)
        endif
    else
        " Default to a literal tab if there's no original mapping
        call ollama#logger#Info("<tab> literal")
        return "\<Tab>"
    endif
endfunction

" Map <Tab> to insert suggestion
function! s:MapTab() abort
    " Create plugs
    inoremap <Plug>(ollama-trigger-completion) <Cmd>call ollama#TriggerCompletion()<CR>
    inoremap <Plug>(ollama-dismiss)        <Cmd>call ollama#Dismiss()<CR>
    inoremap <Plug>(ollama-tab-completion) <C-R>=<SID>HandleTabCompletion()<CR>
    inoremap <Plug>(ollama-insert-line)    <Cmd>call ollama#InsertNextLine()<CR>
    inoremap <Plug>(ollama-insert-word)    <Cmd>call ollama#InsertNextWord()<CR>
    inoremap <Plug>(ollama-next-completion) <Cmd>call ollama#CycleCompletion(1)<CR>
    inoremap <Plug>(ollama-previous-completion) <Cmd>call ollama#CycleCompletion(-1)<CR>
    vnoremap <Plug>(ollama-review)         :call ollama#review#Review()<CR>
    nnoremap <Plug>(ollama-toggle)         <Cmd>call ollama#Toggle()<CR>
    nnoremap <Plug>(ollama-edit)           :call ollama#edit#EditPrompt()<CR>
    vnoremap <Plug>(ollama-edit)           :call ollama#edit#EditPrompt()<CR>

    if !exists('g:ollama_no_tab_map')
        " Save the existing <Tab> mapping in insert mode
        if !exists('g:ollama_original_tab_mapping') || empty(g:ollama_original_tab_mapping)
            call ollama#logger#Info("Mapping <tab> to vim-ollama")
            let g:ollama_original_tab_mapping = maparg('<Tab>', 'i', 0, 1)
            call ollama#logger#Info("Original Mapping: " .. string(g:ollama_original_tab_mapping))
        else
            call ollama#logger#Info("Not mapping <tab> to vim-ollama, because mapping already exists")
        endif

        " Always map tab key, unless the user insists on not using <tab> for AI completion.
        " The plugin has a fallback to the original <tab> mapping if no AI
        " completion is available.
        imap <silent> <Tab> <Plug>(ollama-tab-completion)
    endif
endfunction

function! s:Init() abort
    call ollama#setup#Init()
    call s:MapTab()
    if g:ollama_debounce_time > 0
        augroup ollama_schedule
            autocmd CursorMovedI  * if &buftype != 'prompt' | call ollama#Schedule() | endif
            autocmd InsertLeave   * if &buftype != 'prompt' | call ollama#Dismiss() | endif
        augroup END
    endif
endfunction

" Create autocommand group
augroup ollama
    autocmd!
    autocmd VimEnter              * call s:Init()
    autocmd BufDelete             * call ollama#review#BufDelete(expand("<abuf>"))
    autocmd ColorScheme,VimEnter  * call s:ColorScheme()
augroup END

" Set omnifunc for the current file type
augroup OllamaCompletion
    autocmd!
    autocmd FileType vim.ollama setlocal omnifunc=ollama#config#OmniComplete
    autocmd FileType vim.ollama call ollama#config#SetupHelp()
    autocmd FileType vim.ollama let b:ollama_enabled=0
    " trigger completion when : is pressed
    autocmd FileType vim.ollama inoremap <silent> <buffer> : :<C-X><C-O>
    autocmd FileType vim.ollama inoremap <silent> <buffer> <expr> ' ollama#config#TriggerModelCompletion()
augroup END

call s:ColorScheme()

" Load autoload functions
runtime autoload/ollama.vim

" Define a command to start the chat session
command! -range=% OllamaReview <line1>,<line2>call ollama#review#Review()
command! -range=% OllamaSpellCheck <line1>,<line2>call ollama#review#SpellCheck()
command! -nargs=1 -range=% OllamaTask <line1>,<line2>call ollama#review#Task(<f-args>)
command! -nargs=? -range OllamaEdit call ollama#edit#EditCommand(<q-args>, <line1>, <line2>, <range>)
command! -range=% OllamaExplain <line1>,<line2>call ollama#edit#ExplainCode(<line1>, <line2>)
command! OllamaQuickFix call ollama#edit#QuickFix()
command! OllamaInitAgents call ollama#edit#InitAgents()
command! OllamaChat call ollama#review#Chat()
command! OllamaTodo call ollama#todo#Show()
command! -nargs=1 -complete=customlist,ollama#CommandComplete Ollama call ollama#Command(<f-args>)
command! -nargs=1 OllamaPull call ollama#setup#PullModel(g:ollama_host, <f-args>)

function! s:ShowSandboxStatus(timer) abort
    echohl ModeMsg
    echo g:ollama_bwrap_enabled
          \ ? 'Bubblewrap Sandbox enabled.'
          \ : 'Bubblewrap Sandbox disabled. Use on own risk.'
    echohl None
endfunction

" expand does funky stuff inside of a function need to set it here
let s:ollama_plugin_dir=expand('<sfile>:p:h:h')
function! PluginInit() abort
    " Store plugin path in helper variable to simplify other code
    let g:ollama_plugin_dir=s:ollama_plugin_dir
    if g:ollama_no_maps != 1
        " Setup default mappings
        if empty(mapcheck('<C-]>', 'i'))
            imap <C-]> <Plug>(ollama-dismiss)
        endif
        if empty(mapcheck('<M-Right>', 'i'))
            imap <M-Right> <Plug>(ollama-insert-line)
        endif
        if empty(mapcheck('<M-C-Right>', 'i'))
            imap <M-C-Right> <Plug>(ollama-insert-word)
        endif
        if empty(mapcheck('<M-Down>', 'i'))
            imap <M-Down> <Plug>(ollama-next-completion)
        endif
        if empty(mapcheck('<M-Up>', 'i'))
            imap <M-Up> <Plug>(ollama-previous-completion)
        endif
        if empty(mapcheck('<leader>r', 'v'))
            vmap <leader>r <Plug>(ollama-review)
        endif
        if empty(mapcheck('<leader>e', 'n'))
            nmap <leader>e <Plug>(ollama-edit)
        endif
        if empty(mapcheck('<leader>e', 'v'))
            vmap <leader>e <Plug>(ollama-edit)
        endif
    endif
    call timer_start(0, function('<SID>ShowSandboxStatus'))
endfunction

call PluginInit()
