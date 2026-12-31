" SPDX-License-Identifier: GPL-3.0-or-later
" SPDX-CopyrightText: 2024 Gerhard Gappmeier <gappy1502@gmx.net>
let s:job = v:null
let s:buf = -1
let s:ollama_bufname = 'Ollama Chat'
let s:response_line = -1
let s:response_started = v:false
let s:pending_questions = []
let s:question_index = 0
let s:question_answers = []
let s:question_selected = []

if !exists('g:ollama_review_logfile')
    let g:ollama_review_logfile = tempname() .. '-ollama-review.log'
endif

func! ollama#review#KillChatBot()
    call ollama#logger#Debug("KillChatBot")

    " Interrupt the current request but keep the chat process alive.
    if exists("s:job") && type(s:job) == v:t_job
        call job_stop(s:job, 'int')
    else
        call ollama#logger#Debug("No job to kill")
    endif
endfunc

function! s:StopChatBot() abort
    if exists("s:job") && type(s:job) == v:t_job
        call job_stop(s:job, 'term')
    endif
endfunction

func! s:BufReallyDelete(buf)
    call ollama#logger#Debug("BufReallyDelete " .. a:buf)
    execute "bwipeout! " .. a:buf
endfunc

func! ollama#review#BufDelete(buf)
    call ollama#logger#Debug("BufDelete")
    if a:buf == s:buf
        call ollama#logger#Debug("Deleting buffer " .. a:buf)
        " The buffer was closed by :quit or :q!
        call s:StopChatBot()
        " Undo 'buftype=prompt' and make buffer deletable
        if bufexists(s:buf)
            setlocal buftype=
            setlocal modifiable
        endif
        " We cannot wipe the buffer while being used in autocmd
        call timer_start(10, {-> s:BufReallyDelete(a:buf)})
    endif
endfunc

" Function to find the window containing the buffer
function! s:FindBufferWindow(bufnr)
    for i in range(1, winnr('$'))
        if bufnr(winbufnr(i)) == a:bufnr
            return i
        endif
    endfor
    return -1
endfunction

function! s:StartChat(lines) abort
    let s:response_line = -1
    let s:response_started = v:false

    " Function handling a line of text that has been typed.
    func! TextEntered(text)
        call ollama#logger#Debug("TextEntered: " .. a:text)
        if a:text == ''
            " don't send empty messages
            return
        endif
        " Send the text to a shell with Enter appended.
        call ch_sendraw(s:job, a:text .. "\n")
        let s:response_line = -1
        let s:response_started = v:false
    endfunc

    " Function handling output from the shell without changing the active view.
    func! GotOutput(channel, msg)
        call ollama#logger#Debug("GotOutput: " .. a:msg)

        if !bufexists(s:buf) || !bufloaded(s:buf)
            return
        endif

        " Decode model line breaks; actual newlines frame channel messages.
        let l:msg = substitute(a:msg, '<OLLAMA_NL>', "\n", 'g')
        let l:lines = split(l:msg, "\n", 1)
        let l:normalized_lines = []
        for l:line in l:lines
            if l:line =~# '^#\(StartThinking\|EndThinking\)'
                call add(l:normalized_lines, matchstr(l:line, '^#\(StartThinking\|EndThinking\)'))
                let l:remainder = substitute(l:line, '^#\(StartThinking\|EndThinking\)', '', '')
                if !empty(l:remainder)
                    call add(l:normalized_lines, l:remainder)
                endif
            else
                call add(l:normalized_lines, l:line)
            endif
        endfor
        let l:lines = l:normalized_lines
        let l:first_line = v:true
        for l:line in l:lines
            if l:line =~# '^#Question'
                let l:payload = {}
                try
                    let l:payload = json_decode(strpart(l:line, strlen('#Question')))
                catch
                    let l:payload = {}
                endtry
                if type(l:payload) == v:t_dict && type(get(l:payload, 'questions', v:null)) == v:t_list
                    call s:BeginQuestions(l:payload.questions)
                endif
                let s:response_started = v:false
                let s:response_line = -1
                continue
            endif
            let l:idx = stridx(l:line, "<EOT>")
            if l:idx != -1
                call ollama#logger#Debug("idx=" .. l:idx)
                let l:line = strpart(l:line, 0, l:idx)
            endif

            let l:is_thinking_marker = l:line =~# '^#\(StartThinking\|EndThinking\)$'
            if !s:response_started
                if l:line !=# ''
                    " Insert output immediately before the editable prompt line.
                    let l:line_count = getbufinfo(s:buf)[0].linecount
                    call appendbufline(s:buf, l:line_count - 1, l:line)
                    let s:response_line = l:line_count
                    let s:response_started = v:true
                endif
            elseif !l:first_line || s:response_line == -1 || l:is_thinking_marker
                " Each subsequent channel line starts a new output line.
                let l:line_count = getbufinfo(s:buf)[0].linecount
                call appendbufline(s:buf, l:line_count - 1, l:line)
                let s:response_line = l:line_count
            elseif l:line !=# ''
                let l:old_line = getbufline(s:buf, s:response_line)[0]
                call setbufline(s:buf, s:response_line, l:old_line .. l:line)
            endif
            let l:first_line = v:false

            if l:is_thinking_marker
                let s:response_line = -1
            endif

            if l:idx != -1
                let s:response_started = v:false
                let s:response_line = -1
                if bufwinid(s:buf) == win_getid()
                    startinsert
                endif
            endif
        endfor
        let l:chat_win = s:FindBufferWindow(s:buf)
        if l:chat_win != -1
            call win_execute(l:chat_win, 'setlocal foldmethod=expr foldexpr=ollama#review#ThinkingFold(v:lnum) foldtext=ollama#review#ChatFoldText() foldenable foldlevel=0')
            call win_execute(l:chat_win, 'silent! normal! zx')
        endif
    endfunc

    func! Interrupt(channel) abort
        call ollama#review#KillChatBot()
    endfunc

    " Function handling output from the shell: Add it above the prompt.
    func! GotErrors(channel, msg)
        call ollama#logger#Debug("GotErrors: " .. a:msg)

        let l:bufname = 'stderr'
        let l:bufnr = bufnr(l:bufname)
        if (l:bufnr != -1)
            " buffer already exists
            silent execute 'buffer' l:bufnr
        else
            " create new error buffer
            silent execute 'new' l:bufname
        endif

        setlocal buftype=nofile
        setlocal bufhidden=delete

        call append(line("$"), a:msg)
        stopinsert
    endfunc

    " Function handling the shell exits: close the window.
    func! JobExit(job, status)
        call ollama#logger#Debug("JobExit: " .. a:status)
        if !bufexists(s:buf)
            let s:buf = -1
            return
        endif
        " Switch to the chat buffer
        let l:chat_win = s:FindBufferWindow(s:buf)
        if l:chat_win == -1
            let s:buf = -1
            return
        endif
        execute l:chat_win .. 'wincmd w'
        " Turn off prompt functionality and make the buffer modifiable
        call prompt_setprompt(s:buf, '')
        setlocal buftype=
        setlocal modifiable
        " output info message
        call append(line("$") - 1, "Chat process terminated with exit code " .. a:status)
        call append(line("$") - 1, "Use ':q' or ':bd' to delete this buffer and run ':OllamaChat' again to create a new session.")
        stopinsert
        let s:buf = -1
        " avoid saving and make :q just work
        setlocal nomodified
    endfunc

    let l:model_options = json_encode(g:ollama_chat_options)
    call ollama#logger#Debug("Connecting to Ollama on " .. g:ollama_host .. " using model " .. g:ollama_model)
    call ollama#logger#Debug("model_options=" .. l:model_options)

    " Convert plugin debug level to python logger levels
    let l:log_level = ollama#logger#PythonLogLevel(g:ollama_debug)
    let l:base_url = g:ollama_host
    if g:ollama_chat_provider == 'openai'
        let l:base_url = g:ollama_openai_baseurl
    endif

    let l:script_path = printf('%s/python/chat.py', g:ollama_plugin_dir)
    " Create the Python command
    let l:command = [ g:ollama_python_interpreter,
                \ l:script_path,
                \ '-p', g:ollama_chat_provider,
                \ '-m', g:ollama_chat_model,
                \ '-u', l:base_url,
                \ '-o', l:model_options,
                \ '-t', g:ollama_chat_timeout,
                \ '-l', l:log_level ]
    if g:ollama_nothinking ==# v:true
        let l:command += [ '-n' ]
    endif
    " Check if a system prompt was configured
    if g:ollama_chat_systemprompt != ''
         " add system prompt option
        let l:command += [ '-s', g:ollama_chat_systemprompt ]
    endif
    " Add optional credentialname for looking up the API key
    if g:ollama_openai_credentialname != ''
         " add system prompt option
        let l:command += [ '-k', g:ollama_openai_credentialname ]
    elseif g:ollama_ollama_credentialname != ''
         " add system prompt option
        let l:command += [ '-k', g:ollama_ollama_credentialname ]
    endif

    " Redirect job's IO to buffer
    let job_options = {
        \ 'out_cb': function('GotOutput'),
        \ 'err_cb': function('GotErrors'),
        \ 'exit_cb': function('JobExit'),
        \ }

    " Start a shell in the background.
    let s:job = job_start(l:command, l:job_options)

    " Create chat buffer
    let l:bufname = s:ollama_bufname
    if (s:buf != -1)
        " buffer already exists
        let l:chat_win = s:FindBufferWindow(s:buf)
        " switch to existing buffer
        if l:chat_win != -1
            execute l:chat_win  ..  'wincmd w'
        else
            execute 'buffer' s:buf
        endif
        call s:SetupThinkingFolding()
        " send lines
        if a:lines isnot v:null
            call append(line("$") - 1, a:lines)
            let l:prompt = join(a:lines, "\n")
            call ollama#logger#Debug("Sending prompt '" .. l:prompt .. "'...")
            call ch_sendraw(s:job, l:prompt .. "\n")
        endif
        return
    endif

    " Create new chat buffer
    if exists('g:ollama_split_vertically') && g:ollama_split_vertically == 1
        silent execute 'vnew' l:bufname
    else
        silent execute 'new' l:bufname
    endif
    " Keep Markdown syntax without loading vim-markdown's Markdown ftplugin.
    setlocal filetype=ollama-chat
    setlocal syntax=markdown
    setlocal buftype=prompt
    " enable BufDelete event when closing buffer usig :q!
    setlocal bufhidden=delete
    setlocal noswapfile
    setlocal modifiable
    setlocal wrap
    let l:buf = bufnr('')
    let s:buf = l:buf
    let b:coc_enabled = 0 " disable CoC in chat buffer
    " Create a channel log so we can see what happens.
    if g:ollama_debug >= 4
        call ch_logfile(g:ollama_review_logfile, 'w')
    endif

    " Add a title to the chat buffer
    let l:title = "Chat with '" .. g:ollama_chat_model .. "' (via " .. g:ollama_chat_provider .. ")"
    call append(0, l:title)
    call append(1, repeat('-', len(l:title)))
    call append(2, "(type 'quit' to exit, press CTRL-C to interrupt output)")
    if a:lines isnot v:null
        call append(3, a:lines)
        call ch_sendraw(s:job, join(a:lines, "\n") .. "\n")
    endif

    " connect buffer with job
    call prompt_setcallback(buf, function("TextEntered"))
    call prompt_setinterrupt(buf, function("Interrupt"))
    eval prompt_setprompt(buf, ">>> ")

    " add key mapping for CTRL-C to terminate the chat script
    execute 'nnoremap <buffer> <C-C> :call ollama#review#KillChatBot()<CR>'

    " buftype=prompt change modified. so reset it to easy to :q
    augroup ollama_chat_fix_modified
      au!
      autocmd! TextChanged <buffer> setlocal nomodified
      autocmd! TextChangedI <buffer> setlocal nomodified
    augroup END

    " Highlight the reasoning/thinking output (lines starting with '> ') in italics
    call matchadd('OllamaThinking', '^> .*$')
    call matchadd('OllamaThinking', '^#\(StartThinking\|EndThinking\)$')

    call s:SetupThinkingFolding()

    " start accepting shell commands
    startinsert
endfunction

function! s:BeginQuestions(questions) abort
    if empty(a:questions)
        return
    endif
    let s:pending_questions = a:questions
    let s:question_index = 0
    let s:question_answers = []
    let s:question_selected = []
    call s:ShowCurrentQuestion()
endfunction

function! s:ShowCurrentQuestion() abort
    let l:text = s:pending_questions[s:question_index].question
    call appendbufline(s:buf, getbufinfo(s:buf)[0].linecount - 1, split(l:text, "\n"))
    call s:ShowQuestionMenu()
endfunction

function! s:ShowQuestionMenu() abort
    let l:question = s:pending_questions[s:question_index]
    let l:options = l:question.options
    let l:items = []
    for l:i in range(len(l:options))
        let l:option = l:options[l:i]
        let l:label = l:option.label .. (empty(l:option.description) ? '' : ' - ' .. l:option.description)
        let l:prefix = get(l:option, 'user_prompt', v:false) ? '» ' : ''
        if get(l:question, 'multiple', v:false)
            let l:prefix = (index(s:question_selected, l:i) >= 0 ? 'x ' : '  ')
        endif
        call add(l:items, l:prefix .. (l:i + 1) .. '. ' .. l:label)
    endfor
    call add(l:items, '• Other')
    if get(l:question, 'multiple', v:false)
        call add(l:items, '• Done')
    else
        call add(l:items, '• Cancel')
    endif
    call popup_menu(l:items, #{
          \ title: ' ' .. l:question.header .. (get(l:question, 'multiple', v:false) ? ' (select all that apply)' : '') .. ' ',
          \ callback: function('s:OnQuestionSelected'),
          \ padding: [0, 1, 0, 1],
          \ border: [],
          \ })
endfunction

function! s:OnQuestionSelected(id, result) abort
    let l:question = s:pending_questions[s:question_index]
    let l:options = l:question.options
    let l:other_index = len(l:options) + 1
    let l:final_index = len(l:options) + 2
    if get(l:question, 'multiple', v:false)
        if a:result >= 1 && a:result <= len(l:options)
            let l:i = a:result - 1
            if index(s:question_selected, l:i) >= 0
                call remove(s:question_selected, index(s:question_selected, l:i))
            else
                call add(s:question_selected, l:i)
            endif
            call s:ShowQuestionMenu()
            return
        elseif a:result == l:other_index
            let l:other = input('Other: ')
            if empty(l:other)
                call s:CancelQuestions()
                return
            endif
            call s:CommitMultiSelection(l:question, l:options, l:other)
            call s:AdvanceQuestions()
            return
        endif
        if a:result != l:final_index || empty(s:question_selected)
            call s:CancelQuestions()
            return
        endif
        call s:CommitMultiSelection(l:question, l:options)
        call s:AdvanceQuestions()
        return
    endif
    if a:result <= 0 || a:result == l:final_index
        call s:CancelQuestions()
        return
    endif
    if a:result == l:other_index
        let l:answer = input('Other: ')
        if empty(l:answer)
            call s:CancelQuestions()
            return
        endif
        call add(s:question_answers, l:question.header .. ': ' .. l:answer)
        call s:AdvanceQuestions()
        return
    endif
    let l:option = l:options[a:result - 1]
    if get(l:option, 'user_prompt', v:false)
        let l:answer = input(l:option.label .. ': ')
        if empty(l:answer)
            call s:CancelQuestions()
            return
        endif
        call add(s:question_answers, l:question.header .. ': ' .. l:answer)
    else
        call add(s:question_answers, l:question.header .. ': ' .. l:option.label)
    endif
    call s:AdvanceQuestions()
endfunction

function! s:CommitMultiSelection(question, options, ...) abort
    let l:labels = map(copy(s:question_selected), {_, i -> a:options[i].label})
    let l:other = a:0 > 0 ? a:1 : ''
    let l:line = a:question.header .. ': ' .. join(l:labels, ', ')
    if !empty(l:other)
        let l:line .= ', ' .. l:other
    endif
    call add(s:question_answers, l:line)
endfunction

function! s:AdvanceQuestions() abort
    let s:question_index += 1
    let s:question_selected = []
    if s:question_index < len(s:pending_questions)
        call s:ShowCurrentQuestion()
        return
    endif
    call s:FinishQuestions()
endfunction

function! s:CancelQuestions() abort
    let s:question_answers = []
    call s:FinishQuestions()
endfunction

function! s:FinishQuestions() abort
    let l:answer = join(s:question_answers, "\n")
    let s:pending_questions = []
    let s:question_answers = []
    let s:question_selected = []
    if empty(l:answer)
        return
    endif
    call ollama#logger#Debug('Sending question answer: ' .. l:answer)
    " chat.py treats each unframed line as a separate user turn.
    call ch_sendraw(s:job, '"""' .. "\n" .. l:answer .. "\n" .. '"""' .. "\n")
    let s:response_line = -1
    let s:response_started = v:false
endfunction

function! s:SetupThinkingFolding() abort
    " vim-markdown resets folding on these events; reapply our chat folds after it.
    augroup OllamaReviewThinkingFolding
        autocmd! * <buffer>
        autocmd BufWinEnter,InsertEnter,InsertLeave,CursorHold,CursorHoldI <buffer>
                    \ call ollama#review#SetupThinkingFolds()
    augroup END
    call ollama#review#SetupThinkingFolds()
endfunction

function! ollama#review#SetupThinkingFolds() abort
    " Reapply after vim-markdown's folding autocmds run.
    setlocal nospell
    silent! syntax clear markdownError
    setlocal wrap
    setlocal modifiable
    setlocal foldmethod=expr
    setlocal foldexpr=ollama#review#ThinkingFold(v:lnum)
    setlocal foldtext=ollama#review#ChatFoldText()
    setlocal foldlevel=0
    setlocal foldcolumn=1
    let b:ollama_thinking_fold_cache_tick = -1
endfunction

function! s:ThinkingFoldCache() abort
    let l:tick = b:changedtick
    if get(b:, 'ollama_thinking_fold_cache_tick', -1) == l:tick
        return b:ollama_thinking_fold_cache
    endif
    let l:cache = {}
    let l:inside = v:false
    for l:lnum in range(1, line('$'))
        let l:line = getline(l:lnum)
        if l:line ==# '#StartThinking'
            let l:cache[l:lnum] = 'a1'
            let l:inside = v:true
        elseif l:line ==# '#EndThinking'
            let l:cache[l:lnum] = 's1'
            let l:inside = v:false
        elseif l:inside
            let l:cache[l:lnum] = '='
        else
            let l:cache[l:lnum] = 0
        endif
    endfor
    let b:ollama_thinking_fold_cache = l:cache
    let b:ollama_thinking_fold_cache_tick = l:tick
    return l:cache
endfunction

function! ollama#review#ThinkingFold(lnum) abort
    return get(s:ThinkingFoldCache(), a:lnum, 0)
endfunction

" Compact fold label for the marker-folded thinking output
function! ollama#review#ChatFoldText() abort
    let l:count = 0
    let l:ln = v:foldstart + 1
    while l:ln < v:foldend
        let l:line = getline(l:ln)
        if l:line =~# '^> '
            let l:count += 1
        endif
        let l:ln = l:ln + 1
    endwhile
    if l:count == 0
        return "Thinking..."
    endif
    return "+-- Thinking (" .. l:count .. " lines): "
endfunction

" Creates a chat window with the given prompt and copies the current selection
" into a multiline prompt. The code is formatted using backticks and the
" current filetype.
function! s:StartChatWithContext(prompt, start_line, end_line) abort
    " Validate range
    if a:start_line > a:end_line || a:start_line < 1 || a:end_line > line('$')
        echoerr "Invalid range"
        return
    endif

    let num_lines = a:end_line - a:start_line + 1
    let lines = getline(a:start_line, a:end_line)
    let ft = &filetype !=# '' ? &filetype : 'plaintext'

    " Create prompt with context of code
    let prompt_lines = ['"""', a:prompt, "```"  ..  ft] + lines + ["```", '"""']

    " Debug output for prompt
    call ollama#logger#Debug("Prompt:\n"  ..  join(prompt_lines, "\n"))

    " Start chat (ensure this function is defined elsewhere)
    call s:StartChat(prompt_lines)
endfunction

" Create chat with code review prompt
function! ollama#review#Review() range
    call s:StartChatWithContext("Please review the following code:", a:firstline, a:lastline)
endfunction

" Create chat with spell checking prompt
function! ollama#review#SpellCheck() range
    call s:StartChatWithContext("Please review the following text for spelling errors and provide accurate corrections. Ensure that all words are spelled correctly, and make necessary adjustments to enhance the overall spelling accuracy of the text:", a:firstline, a:lastline)
endfunction

" Create chat window with custom prompt
function! ollama#review#Task(prompt) range
    call s:StartChatWithContext(a:prompt, a:firstline, a:lastline)
endfunction

function ollama#review#Chat()
    call s:StartChat(v:null)
endfunction
