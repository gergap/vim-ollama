" SPDX-License-Identifier: GPL-3.0-or-later
" SPDX-CopyrightText: 2024 Gerhard Gappmeier <gappy1502@gmx.net>
scriptencoding utf-8

let s:popup = 0
let s:timer = 0
let s:bufnr = -1
let s:source_winid = -1
let s:conversation_bufnr = -1
let s:conversation_winid = -1
let s:firstline = 0
let s:lastline = 0
let s:session_range_mode = v:true
let s:session_explain_mode = v:false
let s:session_mode = 'build'
let s:sandbox_session_approvals = {}
let s:sandbox_permanent_approvals = {}
let s:spinner_active = v:false
let s:spinner_frame = 0
let s:spinner_text = ''
let s:spinner_line = 0
let s:spinner_start = []
let s:thinking_line = 0
let s:resume_conversation_insert = v:false
let s:fold_highlight_timer = 0
let s:question_request_id = ''
let s:question_payload = {}
let s:question_index = 0
let s:question_answers = []
let s:question_selected = []
let g:edit_in_progress = 0

if empty(sign_getdefined('OllamaEditChange'))
    call sign_define('OllamaEditChange', {'text': '>', 'texthl': 'DiffChange'})
endif

function! s:CloseProgress() abort
    if s:timer != 0
        call timer_stop(s:timer)
        let s:timer = 0
    endif
    call ollama#edit#StopSpinner(v:false)
endfunction

function! s:RedrawStatusAfterModeChange(timer) abort
    redrawstatus
endfunction

function! ollama#edit#StartSpinner(text) abort
    let s:spinner_active = v:true
    let s:spinner_frame = 0
    let s:spinner_text = 'Waiting for model response...'
    let s:spinner_line = 0
    let s:spinner_start = reltime()
endfunction

function! ollama#edit#StopSpinner(...) abort
    if !s:spinner_active
        return
    endif
    let s:spinner_active = v:false
    if s:spinner_line > 0 && bufexists(s:conversation_bufnr)
        let l:symbol = a:0 > 0 && a:1 ? '✓' : '✗'
        let l:elapsed = empty(s:spinner_start) ? 0.0 : reltimefloat(reltime(s:spinner_start))
        let l:text = substitute(s:spinner_text, '\.\.\.$',
                    \ ' [' .. printf('%.1f', l:elapsed) .. 's]', '')
        call setbufline(s:conversation_bufnr, s:spinner_line, l:symbol .. ' ' .. l:text)
        call setbufvar(s:conversation_bufnr, 'ollama_fold_cache_tick', getbufvar(s:conversation_bufnr, 'changedtick'))
    endif
    let s:spinner_start = []
endfunction

function! ollama#edit#ShowSpinner() abort
    if !s:spinner_active || !bufexists(s:conversation_bufnr)
        return
    endif
    let l:line_count = getbufinfo(s:conversation_bufnr)[0].linecount
    if s:spinner_line == 0
        call appendbufline(s:conversation_bufnr, l:line_count - 1, ['⣾ ' .. s:spinner_text])
        let s:spinner_line = l:line_count
    endif
endfunction

function! s:Spin() abort
    if !s:spinner_active
        return
    endif
    let l:frames = ['⣾', '⣽', '⣻', '⢿', '⡿', '⣟', '⣯', '⣷']
    let s:spinner_frame = (s:spinner_frame + 1) % len(l:frames)
    if s:spinner_line > 0 && bufexists(s:conversation_bufnr)
        call setbufline(s:conversation_bufnr, s:spinner_line, l:frames[s:spinner_frame] .. ' ' .. s:spinner_text)
        call setbufvar(s:conversation_bufnr, 'ollama_fold_cache_tick', getbufvar(s:conversation_bufnr, 'changedtick'))
    endif
endfunction

function! s:OpenConversation(request) abort
    let s:source_winid = win_getid()
    botright new
    setlocal buftype=prompt bufhidden=hide noswapfile
    setlocal filetype=markdown
    setlocal nospell
    " Keep long requests on one logical line; PromptEntered receives one line.
    " Apply this after the filetype so its ftplugin cannot re-enable wrapping.
    setlocal textwidth=0 formatoptions-=t formatoptions-=c formatoptions-=r formatoptions-=o
    setlocal wrap linebreak
    setlocal colorcolumn=
    " avoid showing _ as errors in Markdown
    silent! syntax clear markdownError
    syntax match OllamaEditSpinner /^[⣾⣽⣻⢿⡿⣟⣯⣷]/
    syntax match OllamaEditCheckmark /^✓/
    syntax match OllamaEditCross /^✗/
    syntax match OllamaEditThinking /^> .*/
    highlight default OllamaEditThinking cterm=italic ctermfg=2 gui=italic guifg=#5fd787
    highlight default OllamaEditFoldSuccess ctermfg=0 ctermbg=10 guifg=#1b4332 guibg=#b7e4c7
    highlight default OllamaEditFoldFailed ctermfg=0 ctermbg=9 guifg=#7f1d1d guibg=#f4b8b8
    syntax match OllamaPlanPrompt /^\[Plan\]/ containedin=ALL
    syntax match OllamaBuildPrompt /^\[Build\]/ containedin=ALL
    "setlocal wrap
    setlocal modifiable
    setlocal foldmethod=expr
    setlocal foldexpr=ollama#edit#ConversationFold(v:lnum)
    setlocal foldtext=ollama#edit#ConversationFoldText()
    setlocal foldlevel=0
    let b:ollama_edit_conversation = v:true
    let b:ollama_stick_to_bottom = v:true
    let b:ollama_edit_prompt_history = s:LoadPromptHistory()
    let b:ollama_edit_prompt_history_index = len(b:ollama_edit_prompt_history)
    augroup OllamaEditConversation
        autocmd! * <buffer>
        autocmd BufWinEnter,BufWritePost,InsertEnter,InsertLeave,CursorHold,CursorHoldI <buffer>
                    \ call ollama#edit#SetupConversationFolding()
        autocmd BufWinLeave,BufUnload <buffer> call ollama#edit#ClearFoldHighlights()
        autocmd CursorMoved,CursorMovedI <buffer> call ollama#edit#UpdateStickScroll()
        autocmd WinLeave <buffer> let b:ollama_stick_to_bottom = v:true
    augroup END
    let s:conversation_bufnr = bufnr('%')
    let s:conversation_winid = win_getid()
    let s:thinking_line = 0
    let l:title = 'OllamaEdit'
    let l:intro = empty(a:request) ? ['Type a request and press <Enter>.'] : split('Request: ' .. a:request, "\n", v:true)
    call setline(1, [l:title, repeat('=', strdisplaywidth(l:title)), ''] + l:intro + [''])
    call prompt_setcallback(s:conversation_bufnr, function('ollama#edit#PromptEntered'))
    call prompt_setinterrupt(s:conversation_bufnr, function('ollama#edit#Interrupt'))
    nnoremap <silent><buffer> <C-C> :call ollama#edit#Interrupt(0)<CR>
    call prompt_setprompt(s:conversation_bufnr, '[' .. s:ModeLabel() .. '] >>> ')
    inoremap <silent><buffer> <Tab> <C-R>=ollama#edit#ToggleMode()<CR>
    inoremap <silent><buffer> <Up> <C-R>=ollama#edit#PromptHistory(-1)<CR>
    inoremap <silent><buffer> <Down> <C-R>=ollama#edit#PromptHistory(1)<CR>
    inoremap <silent><buffer> <PageUp> <C-R>=ollama#edit#PromptHistoryCompletion(-1)<CR>
    inoremap <silent><buffer> <PageDown> <C-R>=ollama#edit#PromptHistoryCompletion(1)<CR>
endfunction

function! s:PromptHistoryPath() abort
    return expand('$HOME/.vim/config/ollama-edit-history')
endfunction

function! s:PromptHistoryLimit() abort
    return max([1, str2nr(get(g:, 'ollama_edit_prompt_history_limit', 50))])
endfunction

function! s:LoadPromptHistory() abort
    let l:path = s:PromptHistoryPath()
    if !filereadable(l:path)
        return []
    endif
    try
        let l:history = readfile(l:path, '', s:PromptHistoryLimit())
    catch
        call ollama#logger#Warn('Unable to read OllamaEdit prompt history: ' .. v:exception)
        return []
    endtry
    return filter(l:history, {_, value -> !empty(value)})
endfunction

function! s:SavePromptHistory(history) abort
    let l:path = s:PromptHistoryPath()
    let l:directory = fnamemodify(l:path, ':h')
    if !isdirectory(l:directory)
        try
            call mkdir(l:directory, 'p')
        catch
            call ollama#logger#Warn('Unable to create OllamaEdit prompt history directory: ' .. v:exception)
            return
        endtry
    endif
    let l:temporary = l:path .. '.tmp'
    try
        if writefile(a:history, l:temporary) != 0 || rename(l:temporary, l:path) != 0
            throw 'atomic write failed'
        endif
    catch
        silent! call delete(l:temporary)
        call ollama#logger#Warn('Unable to save OllamaEdit prompt history: ' .. v:exception)
    endtry
endfunction

function! s:AddPromptToHistory(text) abort
    let l:history = get(b:, 'ollama_edit_prompt_history', [])
    if empty(l:history) || l:history[-1] !=# a:text
        call add(l:history, a:text)
    endif
    let l:limit = s:PromptHistoryLimit()
    if len(l:history) > l:limit
        let l:history = l:history[-l:limit:]
    endif
    let b:ollama_edit_prompt_history = l:history
    let b:ollama_edit_prompt_history_index = len(l:history)
    call s:SavePromptHistory(l:history)
endfunction

function! s:ModeLabel() abort
    return s:session_mode ==# 'plan' ? 'Plan' : 'Build'
endfunction

function! s:UpdateActivePrompt() abort
    let l:old_prompt = prompt_getprompt(s:conversation_bufnr)
    let l:new_prompt = '[' .. s:ModeLabel() .. '] >>> '
    let l:line = getline('.')
    let l:cursor_col = col('.')
    if strpart(l:line, 0, strlen(l:old_prompt)) ==# l:old_prompt
        let l:prompt_text = strpart(l:line, strlen(l:old_prompt))
        let l:text_col = max([0, l:cursor_col - strlen(l:old_prompt) - 1])
        let l:line_number = line('.')
        call setline(l:line_number, l:new_prompt .. l:prompt_text)
        call cursor(l:line_number, strlen(l:new_prompt) + l:text_col + 1)
    endif
    call prompt_setprompt(s:conversation_bufnr, l:new_prompt)
endfunction

function! ollama#edit#ToggleMode() abort
    if g:edit_in_progress
        return ''
    endif
    let s:session_mode = s:session_mode ==# 'plan' ? 'build' : 'plan'
    if bufexists(s:conversation_bufnr)
        let l:title = 'OllamaEdit'
        call setbufline(s:conversation_bufnr, 1, l:title)
        call setbufline(s:conversation_bufnr, 2, repeat('=', strdisplaywidth(l:title)))
        call s:UpdateActivePrompt()
    endif
    return ''
endfunction

function! ollama#edit#PromptHistory(direction) abort
    let l:history = get(b:, 'ollama_edit_prompt_history', [])
    if empty(l:history)
        return ''
    endif
    let b:ollama_edit_prompt_completion = {}
    let l:index = get(b:, 'ollama_edit_prompt_history_index', len(l:history))
    if a:direction < 0
        let l:index = max([0, l:index - 1])
    else
        let l:index = min([len(l:history), l:index + 1])
    endif
    let b:ollama_edit_prompt_history_index = l:index
    let l:text = l:index == len(l:history)
                \ ? ''
                \ : l:history[l:index]
    " Replace the active prompt through insert mode; prompt buffers keep the
    " editable prompt separate from the ordinary buffer lines.
    return "\<C-E>\<C-U>" .. l:text
endfunction

function! ollama#edit#PromptHistoryCompletion(direction) abort
    let l:history = get(b:, 'ollama_edit_prompt_history', [])
    if empty(l:history)
        return ''
    endif
    let l:prompt = prompt_getprompt(bufnr('%'))
    let l:line = getline('.')
    let l:text = strpart(l:line, strlen(l:prompt))
    let l:last = get(b:, 'ollama_edit_prompt_completion', {})
    if type(l:last) != v:t_dict || !get(l:last, 'active', v:false)
                \ || get(l:last, 'text', '') !=# l:text
        let l:matches = filter(copy(l:history), {_, value -> strpart(value, 0, strlen(l:text)) ==# l:text})
        let l:last = {'active': v:true, 'prefix': l:text, 'matches': l:matches, 'index': -1, 'text': l:text}
    endif
    let l:matches = get(l:last, 'matches', [])
    if empty(l:matches)
        let b:ollama_edit_prompt_completion = l:last
        return ''
    endif
    let l:index = get(l:last, 'index', -1)
    if l:index < 0
        let l:index = a:direction < 0 ? len(l:matches) - 1 : 0
    elseif a:direction < 0
        let l:index = (l:index - 1 + len(l:matches)) % len(l:matches)
    else
        let l:index = (l:index + 1) % len(l:matches)
    endif
    let l:last.index = l:index
    let l:last.text = l:matches[l:index]
    let b:ollama_edit_prompt_completion = l:last
    return "\<C-E>\<C-U>" .. l:last.text
endfunction

function! ollama#edit#ShowQuestion(request_id, payload) abort
    if type(a:payload) != v:t_dict || type(get(a:payload, 'questions', v:null)) != v:t_list || empty(a:payload.questions)
        return
    endif
    let s:question_request_id = a:request_id
    let s:question_payload = a:payload
    let s:question_index = 0
    let s:question_answers = []
    let s:question_selected = []
    call s:ShowCurrentQuestion()
endfunction

function! s:ShowCurrentQuestion() abort
    call ollama#edit#AppendProgress(s:question_payload.questions[s:question_index].question)
    call s:ShowQuestionMenu()
endfunction

function! s:ShowQuestionMenu() abort
    let l:question = s:question_payload.questions[s:question_index]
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
                \ callback: function('s:QuestionSelected'),
                \ padding: [0, 1, 0, 1],
                \ border: [],
                \ })
endfunction

function! s:QuestionSelected(id, result) abort
    let l:question = s:question_payload.questions[s:question_index]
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
                let s:question_answers = [{'cancelled': v:true}]
                call s:SubmitQuestionAnswers()
                return
            endif
            call s:CommitMultiSelection(l:question, l:options, l:other)
            call s:AdvanceOrSubmitQuestion()
            return
        endif
        if a:result != l:final_index || empty(s:question_selected)
            let s:question_answers = [{'cancelled': v:true}]
            call s:SubmitQuestionAnswers()
            return
        endif
        call s:CommitMultiSelection(l:question, l:options)
        call s:AdvanceOrSubmitQuestion()
        return
    endif
    if a:result <= 0 || a:result == l:final_index
        let s:question_answers = [{'cancelled': v:true}]
        call s:SubmitQuestionAnswers()
        return
    endif
    if a:result == l:other_index
        let l:other = input('Other: ')
        if empty(l:other)
            let s:question_answers = [{'cancelled': v:true}]
            call s:SubmitQuestionAnswers()
            return
        endif
        call add(s:question_answers, {'header': l:question.header,
                    \ 'question': l:question.question,
                    \ 'label': l:other, 'other': v:true})
        call s:AdvanceOrSubmitQuestion()
        return
    endif
    let l:option = l:options[a:result - 1]
    if get(l:option, 'user_prompt', v:false)
        let l:answer = input(l:option.label .. ': ')
        if empty(l:answer)
            let s:question_answers = [{'cancelled': v:true}]
            call s:SubmitQuestionAnswers()
            return
        endif
        call add(s:question_answers, {'header': l:question.header,
                    \ 'question': l:question.question,
                    \ 'label': l:answer, 'other': v:true})
    else
        call add(s:question_answers, {'header': l:question.header,
                    \ 'question': l:question.question,
                    \ 'label': l:option.label})
    endif
    call s:AdvanceOrSubmitQuestion()
endfunction

function! s:CommitMultiSelection(question, options, ...) abort
    let l:labels = map(copy(s:question_selected), {_, i -> a:options[i].label})
    let l:other = a:0 > 0 ? a:1 : ''
    let l:answer = {'header': a:question.header, 'question': a:question.question, 'labels': l:labels}
    if !empty(l:other)
        call add(l:answer.labels, l:other)
        let l:answer.other = v:true
    endif
    call add(s:question_answers, l:answer)
endfunction

function! s:AdvanceOrSubmitQuestion() abort
    if empty(s:question_answers)
        call s:SubmitQuestionAnswers()
        return
    endif
    if get(s:question_answers[-1], 'cancelled', v:false)
        call s:SubmitQuestionAnswers()
        return
    endif
    let s:question_index += 1
    let s:question_selected = []
    if s:question_index < len(s:question_payload.questions)
        call s:ShowCurrentQuestion()
        return
    endif
    call s:SubmitQuestionAnswers()
endfunction

function! s:SubmitQuestionAnswers() abort
    let g:ollama_edit_question_request_id = s:question_request_id
    let g:ollama_edit_question_result = json_encode({'answers': s:question_answers})
    python3 << EOF
import CodeEditor
import json
import vim
CodeEditor.submit_question(
    vim.eval('g:ollama_edit_question_request_id'),
    json.loads(vim.eval('g:ollama_edit_question_result')),
)
EOF
    let s:question_request_id = ''
    let s:question_payload = {}
    let s:question_index = 0
    let s:question_answers = []
    let s:question_selected = []
endfunction

function! ollama#edit#UpdateStickScroll() abort
    if get(b:, 'ollama_internal_update', v:false)
        return
    endif
    let b:ollama_stick_to_bottom = line('.') == line('$')
endfunction

function! s:ConversationFoldText(start_line, end_line) abort
    let l:start = getline(a:start_line)
    let l:label = substitute(l:start, '^#StartDiagnostic\s*', '', '')
    let l:end = getline(a:end_line)
    let l:status = substitute(l:end, '^#EndDiagnostic\s*', '', '')
    if empty(l:label)
        let l:label = 'diagnostic'
    endif
    let l:line_count = a:end_line - a:start_line + 1
    let l:prefix = '+-- ' .. l:line_count .. ' lines: '
    if empty(l:status)
        return l:prefix .. l:label
    endif
    return l:prefix .. l:label .. '  ' .. l:status
endfunction

function! ollama#edit#ConversationFoldText() abort
    return s:ConversationFoldText(v:foldstart, v:foldend)
endfunction

function! s:CloseFoldHighlightPopups() abort
    for l:id in get(b:, 'ollama_fold_highlight_popups', [])
        silent! call popup_close(l:id)
    endfor
    let b:ollama_fold_highlight_popups = []
endfunction

function! ollama#edit#ClearFoldHighlights() abort
    call s:CloseFoldHighlightPopups()
    let b:ollama_fold_highlight_signature = ''
    if s:fold_highlight_timer != 0
        call timer_stop(s:fold_highlight_timer)
        let s:fold_highlight_timer = 0
    endif
endfunction

function! ollama#edit#RefreshFoldHighlights() abort
    if !get(b:, 'ollama_edit_conversation', v:false)
                \ || !exists('*popup_create') || !exists('*screenpos')
                \ || !exists('*win_screenpos')
        return
    endif

    let l:folds = []
    let l:lnum = line('w0')
    let l:last_visible_line = line('w$')
    while l:lnum <= l:last_visible_line
        if getline(l:lnum) !~# '^#StartDiagnostic\>' || foldclosed(l:lnum) != l:lnum
            let l:lnum += 1
            continue
        endif
        let l:end_line = foldclosedend(l:lnum)
        let l:status = substitute(getline(l:end_line), '^#EndDiagnostic\s*', '', '')
        if l:status ==# 'SUCCESS' || l:status ==# 'FAILED'
            let l:position = screenpos(win_getid(), l:lnum, 1)
            if l:position.row > 0 && l:position.col > 0
                call add(l:folds, [l:lnum, l:end_line, l:status,
                            \ l:position.row, l:position.col,
                            \ s:ConversationFoldText(l:lnum, l:end_line)])
            endif
        endif
        let l:lnum = l:end_line + 1
    endwhile

    let l:cursor_position = screenpos(win_getid(), line('.'), col('.'))
    let l:cursor_mask = [0, 0]
    for l:fold in l:folds
        if l:cursor_position.row == l:fold[3]
                    \ && l:cursor_position.col >= l:fold[4]
                    \ && l:cursor_position.col < l:fold[4] + strdisplaywidth(l:fold[5])
            let l:cursor_mask = [l:fold[3], l:cursor_position.col - l:fold[4] + 1]
            break
        endif
    endfor
    let l:signature = string([win_screenpos(win_getid()), winwidth(0), l:folds,
                \ l:cursor_mask])
    if get(b:, 'ollama_fold_highlight_signature', '') ==# l:signature
        return
    endif
    let b:ollama_fold_highlight_signature = l:signature
    call s:CloseFoldHighlightPopups()

    let l:window_position = win_screenpos(win_getid())
    let l:window_right = l:window_position[1] + winwidth(0) - 1
    for l:fold in l:folds
        let l:popup_width = max([1, l:window_right - l:fold[4] + 1])
        let l:options = {
                    \ 'line': l:fold[3],
                    \ 'col': l:fold[4],
                    \ 'pos': 'topleft',
                    \ 'fixed': v:true,
                    \ 'wrap': v:false,
                    \ 'minwidth': l:popup_width,
                    \ 'maxwidth': l:popup_width,
                    \ 'border': [0, 0, 0, 0],
                    \ 'padding': [0, 0, 0, 0],
                    \ 'scrollbar': v:false,
                    \ 'zindex': 10,
                    \ 'highlight': l:fold[2] ==# 'SUCCESS'
                    \     ? 'OllamaEditFoldSuccess' : 'OllamaEditFoldFailed',
                    \ }
        if l:cursor_mask[0] == l:fold[3]
            let l:options.mask = [[l:cursor_mask[1], l:cursor_mask[1], 1, 1]]
        endif
        call add(b:ollama_fold_highlight_popups, popup_create(l:fold[5], l:options))
    endfor
endfunction

function! s:RefreshFoldHighlightsTimer(timer) abort
    if !bufexists(s:conversation_bufnr)
        call timer_stop(a:timer)
        let s:fold_highlight_timer = 0
    elseif s:conversation_winid != -1 && win_id2win(s:conversation_winid) != 0
        call win_execute(s:conversation_winid, 'call ollama#edit#RefreshFoldHighlights()')
    endif
endfunction

function! s:StartFoldHighlightTimer() abort
    if s:fold_highlight_timer == 0 && exists('*popup_create')
                \ && exists('*screenpos') && exists('*win_screenpos')
        let s:fold_highlight_timer = timer_start(150, function('s:RefreshFoldHighlightsTimer'),
                    \ {'repeat': -1})
    endif
endfunction

function! s:ConversationFoldCache() abort
    let l:tick = b:changedtick
    if get(b:, 'ollama_fold_cache_tick', -1) == l:tick
        return b:ollama_fold_cache
    endif

    let l:cache = {}
    let l:inside = v:false
    for l:lnum in range(1, line('$'))
        let l:line = getline(l:lnum)
        if l:line =~# '^#StartDiagnostic\>'
            let l:cache[l:lnum] = 'a1'
            let l:inside = v:true
        elseif l:line =~# '^#EndDiagnostic\>'
            let l:cache[l:lnum] = 's1'
            let l:inside = v:false
        elseif l:inside
            let l:cache[l:lnum] = '='
        else
            let l:cache[l:lnum] = 0
        endif
    endfor
    let b:ollama_fold_cache = l:cache
    let b:ollama_fold_cache_tick = l:tick
    return l:cache
endfunction

function! ollama#edit#ConversationFold(lnum) abort
    return get(s:ConversationFoldCache(), a:lnum, 0)
endfunction

function! ollama#edit#SetupConversationFolding() abort
    if get(b:, 'ollama_edit_conversation', v:false)
        if &l:foldmethod !=# 'expr'
            setlocal foldmethod=expr
        endif
        if &l:foldexpr !=# 'ollama#edit#ConversationFold(v:lnum)'
            setlocal foldexpr=ollama#edit#ConversationFold(v:lnum)
        endif
        call s:StartFoldHighlightTimer()
        call ollama#edit#RefreshFoldHighlights()
    endif
endfunction

function! s:PrepareConversation(request) abort
    if !bufexists(s:conversation_bufnr) || !win_gotoid(s:conversation_winid)
        call s:OpenConversation(a:request)
        return
    endif
    let l:line_count = getbufinfo(s:conversation_bufnr)[0].linecount
    if getbufvar(s:conversation_bufnr, 'ollama_stick_to_bottom', v:true)
        call win_execute(s:conversation_winid, 'silent! normal! G')
    endif
endfunction

function! ollama#edit#AppendProgress(text) abort
    if bufexists(s:conversation_bufnr)
        let l:stick = getbufvar(s:conversation_bufnr, 'ollama_stick_to_bottom', v:true)
        let l:internal_update = getbufvar(s:conversation_bufnr, 'ollama_internal_update', v:false)
        call setbufvar(s:conversation_bufnr, 'ollama_internal_update', v:true)
        try
        let l:line_count = getbufinfo(s:conversation_bufnr)[0].linecount
        call appendbufline(s:conversation_bufnr, l:line_count - 1, split(a:text, "\n", v:true))
        if l:stick && s:conversation_winid != -1 && win_id2win(s:conversation_winid) != 0
            call win_execute(s:conversation_winid, 'silent! normal! G')
        endif
        finally
            call setbufvar(s:conversation_bufnr, 'ollama_internal_update', l:internal_update)
        endtry
    endif
endfunction

function! ollama#edit#AppendThinking(text) abort
    if !bufexists(s:conversation_bufnr)
        return
    endif
    let l:parts = split(a:text, "\n", v:true)
    if empty(l:parts)
        return
    endif
    if s:thinking_line > 0 && l:parts[0] !=# ''
        let l:current = getbufline(s:conversation_bufnr, s:thinking_line)[0]
        call setbufline(s:conversation_bufnr, s:thinking_line, l:current .. l:parts[0])
        call remove(l:parts, 0)
    endif
    if !empty(l:parts)
        let l:lines = map(l:parts, {_, value -> '> ' .. value})
        let l:line_count = getbufinfo(s:conversation_bufnr)[0].linecount
        call appendbufline(s:conversation_bufnr, l:line_count - 1, l:lines)
        let s:thinking_line = l:line_count - 1 + len(l:lines)
    endif
endfunction

function! ollama#edit#ContextStatus() abort
    return get(g:, 'ollama_context_status', '')
endfunction

function! s:FormatContextTokens(value) abort
    if a:value == 0
        return '0K'
    endif
    if a:value < 1000
        return string(a:value)
    endif
    return substitute(printf('%.1fK', a:value / 1000.0), '\.0K$', 'K', '')
endfunction

function! ollama#edit#ContextBudgetStatus() abort
    let l:used = max([0, get(g:, 'ollama_context_used_tokens', 0)])
    let l:limit = get(g:, 'ollama_context_limit_tokens', 0)
    if l:limit <= 0
        let l:options = get(g:, 'ollama_edit_options', {})
        let l:configured_limit = type(l:options) == v:t_dict ? get(l:options, 'num_ctx', 0) : 0
        if type(l:configured_limit) == v:t_number && l:configured_limit > 0
            let l:limit = l:configured_limit
        else
            let l:limit = get(g:, 'ollama_autocompact_context_limit', 32768)
        endif
    endif
    return '~' .. s:FormatContextTokens(l:used) .. '/' .. s:FormatContextTokens(l:limit)
endfunction

function! ollama#edit#ContextProgressStatus() abort
    let l:percentage = max([0, get(g:, 'ollama_context_percentage', 0)])
    let l:percentage = min([100, l:percentage])
    let l:width = 10
    let l:filled = float2nr(round(l:percentage * l:width / 100.0))
    return '[' .. repeat('█', l:filled) .. repeat('░', l:width - l:filled) .. '] ~' .. l:percentage .. '%'
endfunction

function! ollama#edit#TaskTopicStatus() abort
    let l:topic = get(g:, 'ollama_task_topic', '')
    return empty(l:topic) ? '' : 'Task: ' .. l:topic
endfunction

function! ollama#edit#AppendDiagnostic(title, content, ...) abort
    if !bufexists(s:conversation_bufnr) || empty(a:content)
        return
    endif
    let l:append = a:0 > 0 && a:1
    let l:status = a:0 > 1 ? a:2 : ''
    let l:refresh_fold_highlights = v:false
    let l:internal_update = getbufvar(s:conversation_bufnr, 'ollama_internal_update', v:false)
    let l:stick = getbufvar(s:conversation_bufnr, 'ollama_stick_to_bottom', v:true)
    call setbufvar(s:conversation_bufnr, 'ollama_internal_update', v:true)
    try
    let l:line_count = getbufinfo(s:conversation_bufnr)[0].linecount
    let l:end_line = -1
    if l:append
        let l:insert_at = -1
        for l:idx in range(l:line_count, 1, -1)
            if getbufline(s:conversation_bufnr, l:idx)[0] =~# '^#EndDiagnostic\>'
                let l:insert_at = l:idx - 1
                let l:end_line = l:idx
                break
            endif
        endfor
    else
        let l:insert_at = l:line_count - 1
    endif
    if l:insert_at < 0
        return
    endif
    let l:lines = l:append ? split(a:content, "\n", v:true) : ['#StartDiagnostic ' .. a:title] + split(a:content, "\n", v:true) + ['#EndDiagnostic']
    call appendbufline(s:conversation_bufnr, l:insert_at, l:lines)
    if l:append && !empty(l:status) && l:end_line >= 0
        let l:n = len(l:lines)
        for l:i in range(l:end_line, l:end_line + l:n)
            if l:i > 0 && getbufline(s:conversation_bufnr, l:i)[0] =~# '^#EndDiagnostic\>'
                call setbufline(s:conversation_bufnr, l:i, '#EndDiagnostic ' .. l:status)
                let l:refresh_fold_highlights = v:true
                break
            endif
        endfor
    endif
    if l:stick && s:conversation_winid != -1 && win_id2win(s:conversation_winid) != 0
        " Keep diagnostic folds closed without toggling the fold under the cursor.
        call win_execute(s:conversation_winid, 'silent! setlocal foldlevel=0')
        call win_execute(s:conversation_winid, 'silent! normal! G')
    endif
    if l:refresh_fold_highlights
        call s:StartFoldHighlightTimer()
        if s:conversation_winid != -1 && win_id2win(s:conversation_winid) != 0
            call win_execute(s:conversation_winid, 'call ollama#edit#RefreshFoldHighlights()')
        endif
    endif
    finally
        call setbufvar(s:conversation_bufnr, 'ollama_internal_update', l:internal_update)
    endtry
endfunction

function! ollama#edit#RefreshNERDTree() abort
    if !exists('*NERDTreeRefreshRoot') && exists(':NERDTreeRefreshRoot') != 2
        return
    endif
    for l:window in getwininfo()
        if getbufvar(l:window.bufnr, '&filetype') !=# 'nerdtree'
            continue
        endif
        if exists('*NERDTreeRefreshRoot')
            call win_execute(l:window.winid, 'silent call NERDTreeRefreshRoot()')
        else
            call win_execute(l:window.winid, 'silent NERDTreeRefreshRoot')
        endif
    endfor
endfunction

function! ollama#edit#ShowFile(path) abort
    let l:path = simplify(g:ollama_edit_cwd .. '/' .. a:path)
    if !filereadable(l:path)
        return
    endif

    let l:target_path = simplify(fnamemodify(l:path, ':p'))
    let l:target_bufnr = bufnr(l:target_path)
    let l:target_winid = -1

    " Reuse a visible window already showing the tool-created file first.
    if l:target_bufnr > 0
        for l:winid in win_findbuf(l:target_bufnr)
            if getbufvar(winbufnr(l:winid), '&filetype') !=# 'nerdtree'
                let l:target_winid = l:winid
                break
            endif
        endfor
    endif

    " Otherwise reuse an unmodified normal code window, never a NERDTree or
    " conversation window. This avoids losing unrelated user edits.
    if l:target_winid == -1
        for l:window in getwininfo()
            let l:bufnr = l:window.bufnr
            if getbufvar(l:bufnr, '&buftype') ==# ''
                        \ && getbufvar(l:bufnr, '&filetype') !=# 'nerdtree'
                        \ && !getbufvar(l:bufnr, '&modified')
                let l:target_winid = l:window.winid
                break
            endif
        endfor
    endif

    " Open a split only if no reusable code window is available.
    if l:target_winid == -1
        botright new
        let l:target_winid = win_getid()
    endif

    if !win_gotoid(l:target_winid)
        return
    endif
    " The worker may have written the file since Vim last loaded it. An
    " unmodified buffer can be refreshed safely; a modified one is preserved.
    if expand('%:p') !=# l:target_path
        execute 'edit! ' .. fnameescape(l:path)
    elseif !&modified
        execute 'edit! ' .. fnameescape(l:path)
    endif
    " Tool operations can update this file outside Vim while the buffer is open.
    setlocal autoread
    normal! gg
endfunction

function! ollama#edit#ShowChanges(ranges) abort
    if s:source_winid == -1 || !win_gotoid(s:source_winid)
        return
    endif
    if bufnr('%') != s:bufnr
        execute 'buffer ' .. s:bufnr
    endif
    call sign_unplace('OllamaEdit', {'buffer': s:bufnr})
    let l:seen = {}
    for l:range in a:ranges
        for l:line in range(l:range[0], l:range[1])
            if !has_key(l:seen, l:line)
                call sign_place(0, 'OllamaEdit', 'OllamaEditChange', s:bufnr, {'lnum': l:line, 'priority': 10})
                let l:seen[l:line] = v:true
            endif
        endfor
    endfor
    if !empty(l:seen)
        call cursor(a:ranges[0][0], 1)
        normal! zz
    endif
endfunction

function! ollama#edit#StripTrailingWhitespace(bufnr, ranges) abort
    for l:range in a:ranges
        for l:line_number in range(l:range[0], l:range[1])
            let l:line = getbufline(a:bufnr, l:line_number)
            if empty(l:line)
                continue
            endif
            let l:clean = substitute(l:line[0], '\s\+$', '', '')
            if l:clean !=# l:line[0]
                call setbufline(a:bufnr, l:line_number, l:clean)
            endif
        endfor
    endfor
endfunction

function! ollama#edit#SubmitMakeResult(request_id, result) abort
    let l:result_json = json_encode(a:result)
    python3 << EOF
import json
import vim
CodeEditor.submit_make_result(vim.eval('a:request_id'), json.loads(vim.eval('l:result_json')))
EOF
endfunction

function! ollama#edit#ConfirmMemory(request_id, target, arguments) abort
    let l:filename = a:target ==# 'user' ? 'USER.md' : 'MEMORY.md'
    let l:choice = confirm('Allow OllamaEdit to update global ' .. l:filename .. '?', "&Allow\n&Cancel", 2)
    call ollama#edit#SubmitMakeResult(a:request_id, {'allowed': l:choice == 1})
endfunction

function! ollama#edit#ConfirmSkillManage(request_id, scope, arguments) abort
    if a:scope !=# 'global'
        call ollama#edit#SubmitMakeResult(a:request_id, {'allowed': v:true})
        return
    endif
    let l:choice = confirm('Allow OllamaEdit to update global Skills?', "&Allow\n&Cancel", 2)
    call ollama#edit#SubmitMakeResult(a:request_id, {'allowed': l:choice == 1})
endfunction

function! s:CollectMakeOutput(state, channel, message) abort
    if !empty(a:message)
        call add(a:state.output, a:message)
    endif
endfunction

function! s:SandboxWrap(command, write_paths, ...) abort
    if !get(g:, 'ollama_bwrap_enabled', v:false)
        return a:command
    endif
    let l:bwrap = get(g:, 'ollama_bwrap_command', 'bwrap')
    if type(l:bwrap) != v:t_string || empty(l:bwrap) || !executable(l:bwrap)
        throw 'bubblewrap is enabled but was not found: ' .. string(l:bwrap)
    endif
    let l:root = simplify(fnamemodify(g:ollama_edit_cwd, ':p'))
    let l:working_directory = a:0 > 0 ? a:1 : l:root
    let l:network_allowed = get(g:, 'ollama_bwrap_network', v:false)
                \ || (a:0 > 1 && a:2)
    let l:command = [l:bwrap, '--die-with-parent', '--new-session', '--unshare-all',
                \ '--proc', '/proc', '--dev', '/dev', '--tmpfs', '/tmp']
    if l:network_allowed
        call filter(l:command, 'v:val !=# "--unshare-all"')
    endif
    for l:directory in ['/usr', '/usr/local', '/bin', '/sbin', '/lib', '/lib64', '/etc']
        if isdirectory(l:directory)
            call extend(l:command, ['--ro-bind', l:directory, l:directory])
        endif
    endfor
    if l:network_allowed && filereadable('/etc/resolv.conf')
        " /etc/resolv.conf is often a symlink into /run, which is not mounted.
        let l:resolv_target = resolve('/etc/resolv.conf')
        if getftype('/etc/resolv.conf') ==# 'link' && filereadable(l:resolv_target)
            let l:target = ''
            for l:part in split(substitute(fnamemodify(l:resolv_target, ':h'), '^/', '', ''), '/')
                let l:target ..= '/' .. l:part
                call add(l:command, '--dir')
                call add(l:command, l:target)
            endfor
            call extend(l:command, ['--ro-bind', l:resolv_target, l:resolv_target])
        else
            call extend(l:command, ['--ro-bind', '/etc/resolv.conf', '/etc/resolv.conf'])
        endif
    endif
    let l:readonly_paths = get(g:, 'ollama_bwrap_readonly_paths', [])
    if type(l:readonly_paths) != v:t_list
        throw 'ollama_bwrap_readonly_paths must be a list of absolute files or directories'
    endif
    for l:readonly_path in l:readonly_paths
        if type(l:readonly_path) != v:t_string || l:readonly_path !~# '^/'
            throw 'bubblewrap read-only paths must be absolute strings'
        endif
        let l:path = simplify(resolve(l:readonly_path))
        if getftype(l:readonly_path) ==# 'link' || empty(l:path)
                    \ || (!filereadable(l:path) && !isdirectory(l:path))
            throw 'bubblewrap read-only path must be an existing regular file or directory: ' .. l:readonly_path
        endif
        call extend(l:command, ['--ro-bind', l:path, l:path])
    endfor
    call extend(l:command, ['--ro-bind', l:root, l:root])
    for l:relative in a:write_paths
        if type(l:relative) != v:t_string || empty(l:relative)
            throw 'bubblewrap write paths must be non-empty strings'
        endif
        let l:path = simplify(fnamemodify(l:root .. '/' .. l:relative, ':p'))
        if l:path !=# l:root && strpart(l:path, 0, strlen(l:root) + 1) !=# l:root .. '/'
                    \ || getftype(l:path) ==# 'link' || !isdirectory(l:path)
            throw 'bubblewrap write path must be an existing project directory: ' .. l:relative
        endif
        call extend(l:command, ['--bind', l:path, l:path])
    endfor
    call extend(l:command, ['--chdir', l:working_directory, '--'] + a:command)
    return l:command
endfunction

function! s:SandboxPermanentApprovalFile() abort
    return expand('$HOME/.vim/config/ollama-sandbox-approvals.json')
endfunction

function! s:LoadSandboxPermanentApprovals() abort
    let l:file = s:SandboxPermanentApprovalFile()
    if !filereadable(l:file) || getftype(l:file) ==# 'link'
        return {}
    endif
    try
        let l:approvals = json_decode(join(readfile(l:file), "\n"))
        if type(l:approvals) == v:t_dict
            " Read the original key/value format for migration.
            return l:approvals
        endif
        if type(l:approvals) != v:t_list
            return {}
        endif
        let l:keys = {}
        for l:approval in l:approvals
            if type(l:approval) != v:t_dict
                        \ || type(get(l:approval, 'tool', v:null)) != v:t_string
                        \ || type(get(l:approval, 'command', v:null)) != v:t_list
                continue
            endif
            if !empty(filter(copy(l:approval.command), 'type(v:val) != v:t_string'))
                continue
            endif
            let l:key = l:approval.tool .. "\n" .. join(l:approval.command, "\n")
            let l:keys[l:key] = v:true
        endfor
        return l:keys
    catch
        return {}
    endtry
endfunction

function! s:SaveSandboxPermanentApprovals(approvals) abort
    let l:file = s:SandboxPermanentApprovalFile()
    let l:directory = fnamemodify(l:file, ':h')
    if !isdirectory(l:directory)
        call mkdir(l:directory, 'p')
    endif
    if getftype(l:file) ==# 'link'
        throw 'permanent sandbox approval file must not be a symbolic link'
    endif
    let l:lines = ['[']
    let l:keys = keys(a:approvals)
    let l:key_count = 0
    for l:key in l:keys
        let l:parts = split(l:key, "\n")
        if len(l:parts) >= 2 && !empty(l:parts[0])
            let l:key_count += 1
        endif
    endfor
    let l:key_index = 0
    for l:key in l:keys
        let l:parts = split(l:key, "\n")
        if len(l:parts) < 2 || empty(l:parts[0])
            continue
        endif
        let l:tool = remove(l:parts, 0)
        call add(l:lines, '  {')
        call add(l:lines, '    "tool": ' .. json_encode(l:tool) .. ',')
        call add(l:lines, '    "command": [')
        for l:argument_index in range(len(l:parts))
            let l:comma = l:argument_index + 1 < len(l:parts) ? ',' : ''
            call add(l:lines, '      ' .. json_encode(l:parts[l:argument_index]) .. l:comma)
        endfor
        call add(l:lines, '    ]')
        let l:key_index += 1
        call add(l:lines, '  }' .. (l:key_index < l:key_count ? ',' : ''))
    endfor
    call add(l:lines, ']')
    call writefile(l:lines, l:file, 's')
endfunction

function! s:SandboxApprovalMatches(approvals, tool, command) abort
    let l:exact_key = a:tool .. "\n" .. join(a:command, "\n")
    if get(a:approvals, l:exact_key, v:false)
        return v:true
    endif
    for l:key in keys(a:approvals)
        let l:parts = split(l:key, "\n")
        if len(l:parts) < 3 || l:parts[0] !=# a:tool
            continue
        endif
        let l:pattern = l:parts[1:]
        if l:pattern[-1] !=# '*' || len(a:command) < len(l:pattern)
            continue
        endif
        let l:matches = v:true
        for l:index in range(len(l:pattern) - 2)
            if l:pattern[l:index] !=# a:command[l:index]
                let l:matches = v:false
                break
            endif
        endfor
        if l:matches
            return v:true
        endif
    endfor
    return v:false
endfunction

function! s:SmartSandboxCommand(command) abort
    if len(a:command) < 2
        return copy(a:command)
    endif
    let l:positional = []
    for l:index in range(1, len(a:command) - 1)
        if a:command[l:index] !~# '^-' && a:command[l:index] !=# '*'
            call add(l:positional, l:index)
        endif
    endfor
    if empty(l:positional)
        return copy(a:command)
    endif
    " Preserve the first command group (for example glab ci), while replacing
    " file operands and nested subcommands with a token-level suffix wildcard.
    let l:keep_until = len(l:positional) > 1 ? l:positional[0] : l:positional[-1] - 1
    let l:smart = a:command[0 : l:keep_until]
    call add(l:smart, '*')
    return l:smart ==# a:command ? copy(a:command) : l:smart
endfunction

function! s:ConfirmSandbox(tool, command, ...) abort
    let l:allowlisted = a:0 > 1 && a:2
    let l:approval_command = a:0 > 0 ? a:1 : a:command
    let l:network_allowed = a:0 > 2 && a:3
    if !get(g:, 'ollama_bwrap_enabled', v:false)
        return v:true
    endif
    if !get(g:, 'ollama_bwrap_confirm', v:true)
        if l:allowlisted
            call ollama#edit#AppendProgress('Execution allowed per allowlist')
        endif
        return v:true
    endif
    let l:key = a:tool .. "\n" .. join(l:approval_command, "\n")
    if s:SandboxApprovalMatches(s:sandbox_session_approvals, a:tool, l:approval_command)
        if l:allowlisted
            call ollama#edit#AppendProgress('Execution allowed per allowlist')
        endif
        return v:true
    endif
    if empty(s:sandbox_permanent_approvals)
        let s:sandbox_permanent_approvals = s:LoadSandboxPermanentApprovals()
    endif
    if s:SandboxApprovalMatches(s:sandbox_permanent_approvals, a:tool, l:approval_command)
        if l:allowlisted
            call ollama#edit#AppendProgress('Execution allowed per allowlist')
        endif
        return v:true
    endif
    let l:network_summary = l:network_allowed ? 'network access enabled' : 'network access disabled'
    let l:summary = a:tool ==# 'execute' && get(g:, 'ollama_bwrap_execute_allow_project_write', v:false)
                \ ? 'Run the selected executable with project files writable and ' .. l:network_summary .. '?'
                \ : a:tool ==# 'execute'
                \ ? 'Run the selected executable with project files read-only and ' .. l:network_summary .. '?'
                \ : 'Run the configured checker with project files read-only and network access disabled?'
    if a:tool ==# 'execute' && a:0 > 0
        let l:display_command = join(map(copy(a:1), 'shellescape(v:val)'), ' ')
        let l:summary = "Execute:\n  " .. l:display_command .. "\n\n" .. l:summary
    endif
    call ollama#edit#AppendProgress('Waiting for execution confirmation')
    let l:smart_command = a:tool ==# 'execute' && a:0 > 0 ? s:SmartSandboxCommand(a:1) : []
    let l:has_smart = !empty(l:smart_command) && l:smart_command !=# a:1
    if l:has_smart
        let l:smart_display_command = join(map(copy(l:smart_command), 'shellescape(v:val)'), ' ')
        let l:summary ..= "\n\nSmart permanent pattern:\n  " .. l:smart_display_command
    endif
    let l:choices = l:has_smart
                \ ? "Allow &Once\nAllow for &Session\nAllow &Permanent (exact)\n&Allow smart permanent\n&Cancel"
                \ : "Allow &Once\nAllow for &Session\nAllow &Permanent\n&Cancel"
    let l:choice = confirm(l:summary, l:choices, l:has_smart ? 5 : 4)
    if l:choice == 2
        let s:sandbox_session_approvals[l:key] = v:true
        return v:true
    endif
    if l:choice == 3 || (l:has_smart && l:choice == 4)
        let l:permanent_command = l:has_smart && l:choice == 4 ? l:smart_command : l:approval_command
        let l:permanent_key = a:tool .. "\n" .. join(l:permanent_command, "\n")
        let l:updated = copy(s:sandbox_permanent_approvals)
        let l:updated[l:permanent_key] = v:true
        try
            call s:SaveSandboxPermanentApprovals(l:updated)
        catch
            echohl WarningMsg
            echomsg 'Could not save permanent sandbox approval: ' .. v:exception
            echohl None
            return v:false
        endtry
        let s:sandbox_permanent_approvals = l:updated
        return v:true
    endif
    return l:choice == 1
endfunction

function! s:MakeDiagnostics(lines, cwd, errorformat) abort
    let l:lines = copy(a:lines)
    let l:dir = a:cwd
    let l:efm = a:errorformat
    " mk reports both the actual build directory and whether it ran Cargo.
    " Other build commands keep the source buffer's errorformat.
    let l:marker = matchlist(get(l:lines, 0, ''), '^vim-ollama-mk: \(cargo\|build\): \(.*\)$')
    if !empty(l:marker)
        call remove(l:lines, 0)
        let l:dir = l:marker[2]
        if l:marker[1] ==# 'cargo'
            let l:efm = get(g:, 'ollama_cargo_errorformat', l:efm)
        endif
    endif
    let l:parsed = getqflist({
                \ 'lines': ['vim-ollama-build-dir: ' .. l:dir] + l:lines,
                \ 'efm': '%Dvim-ollama-build-dir: %f,' .. l:efm,
                \ }).items
    " The synthetic directory entry sets Vim's base for relative filenames,
    " but is not itself a diagnostic.
    call setqflist(l:parsed[1:], 'r')

    let l:result = {'diagnostics': [], 'errors': 0, 'warnings': 0, 'output': join(l:lines, "\n")}
    let l:prefix = fnamemodify(a:cwd, ':p')
    for l:item in l:parsed[1:]
        let l:type = toupper(l:item.type)
        if empty(l:type)
            let l:type = l:item.text =~? '\<\(error\|fatal\)\>' ? 'E' :
                        \ l:item.text =~? '\<warning\>' ? 'W' : ''
        endif
        if l:type !=# 'E' && l:type !=# 'W'
            continue
        endif
        let l:result[l:type ==# 'E' ? 'errors' : 'warnings'] += 1
        let l:filename = l:item.bufnr > 0 ? fnamemodify(bufname(l:item.bufnr), ':p') : ''
        if stridx(l:filename, l:prefix) == 0
            let l:filename = strpart(l:filename, strlen(l:prefix))
        endif
        call add(l:result.diagnostics, {
                    \ 'filename': l:filename,
                    \ 'lnum': l:item.lnum,
                    \ 'col': l:item.col,
                    \ 'type': l:type,
                    \ 'text': l:item.text,
                    \ })
    endfor
    return l:result
endfunction

function! s:FinishMake(request_id, state) abort
    " Vim can report process exit before delivering the last output lines.
    if !has_key(a:state, 'status') || !get(a:state, 'closed', v:false)
        return
    endif
    try
        let l:build = s:MakeDiagnostics(a:state.output, a:state.cwd, a:state.errorformat)
        let l:ok = a:state.status == 0
        let l:target = a:state.target
        let l:result = {
                    \ 'ok': l:ok,
                    \ 'message': l:ok ? (l:build.warnings > 0 ? printf('Vim makeprg (target: %s) completed with warnings (%d)', l:target, l:build.warnings) : printf('Vim makeprg (target: %s) completed successfully', l:target)) : printf('Vim makeprg (target: %s) failed (exit %d, errors: %d, warnings: %d)', l:target, a:state.status, l:build.errors, l:build.warnings),
                    \ 'output': l:build.output,
                    \ 'diagnostics': l:build.diagnostics,
                    \ }
    catch
        let l:result = {'ok': v:false, 'message': 'Vim makeprg (target: ' .. get(a:state, 'target', '[default]') .. ') failed: ' .. v:exception, 'output': join(a:state.output, "\n"), 'diagnostics': []}
    endtry
    call ollama#edit#SubmitMakeResult(a:request_id, l:result)
endfunction

function! s:MakeExited(request_id, state, job, status) abort
    let a:state.status = a:status
    call s:FinishMake(a:request_id, a:state)
endfunction

function! s:MakeClosed(request_id, state, channel) abort
    let a:state.closed = v:true
    call s:FinishMake(a:request_id, a:state)
endfunction

function! ollama#edit#RunMake(request_id, arguments) abort
    let l:state = {'target': '[default]'}
    try
        for l:buffer in getbufinfo({'bufloaded': 1})
            call setbufvar(l:buffer.bufnr, '&autoread', 1)
        endfor
        let l:state = {
                    \ 'output': [],
                    \ 'cwd': g:ollama_edit_cwd,
                    \ 'errorformat': getbufvar(s:bufnr, '&errorformat'),
                    \ 'target': '[default]',
                    \ }
        let l:options = {
                    \ 'cwd': l:state.cwd,
                    \ 'env': {'VIM_OLLAMA_MK_INFO': '1'},
                    \ 'out_cb': function('s:CollectMakeOutput', [l:state]),
                    \ 'err_io': 'out',
                    \ 'close_cb': function('s:MakeClosed', [a:request_id, l:state]),
                    \ 'exit_cb': function('s:MakeExited', [a:request_id, l:state]),
                    \ }
        if type(a:arguments) != v:t_string && type(a:arguments) != v:t_list
            throw 'make arguments must be a string or list of target names'
        endif
        let l:targets = type(a:arguments) == v:t_list ? a:arguments : split(a:arguments)
        let l:state.target = empty(l:targets) ? '[default]' : join(l:targets, ' ')
        let l:command = getbufvar(s:bufnr, '&makeprg')
        if type(l:command) != v:t_string
            throw 'makeprg must be a string, got ' .. typename(l:command)
        endif
        for l:target in l:targets
            if type(l:target) != v:t_string || l:target =~# '^-' || l:target !~# '^[A-Za-z0-9_./:+-]\+$'
                throw 'make tool accepts only make target names; shell commands and options are not allowed'
            endif
            let l:command .= ' ' .. shellescape(l:target)
        endfor
        " makeprg may point to the secure scripts/mk helper, which provides
        " its own bubblewrap sandbox and lives outside the project directory.
        let l:job = job_start(['/bin/sh', '-c', l:command], l:options)
        if job_status(l:job) ==# 'fail'
            throw 'failed to start configured makeprg'
        endif
    catch
        call ollama#edit#SubmitMakeResult(a:request_id, {'ok': v:false, 'message': 'Vim makeprg (target: ' .. get(l:state, 'target', '[default]') .. ') failed: ' .. v:exception .. ' (' .. v:throwpoint .. ')', 'output': '', 'diagnostics': []})
    endtry
endfunction

function! s:FinishCheck(request_id, state, job, status) abort
    let l:output = join(a:state.output, "\n")
    call setqflist([], 'r', {'lines': a:state.output, 'efm': a:state.errorformat})
    let l:diagnostics = []
    for l:item in getqflist()
        call add(l:diagnostics, {
                    \ 'filename': get(l:item, 'filename', ''),
                    \ 'lnum': get(l:item, 'lnum', 0),
                    \ 'col': get(l:item, 'col', 0),
                    \ 'type': get(l:item, 'type', ''),
                    \ 'text': get(l:item, 'text', ''),
                    \ })
    endfor
    let l:result = {
                \ 'ok': a:status == 0 && empty(l:diagnostics),
                \ 'message': a:status == 0 && empty(l:diagnostics) ? 'checker completed without diagnostics' : 'checker returned diagnostics',
                \ 'output': l:output,
                \ 'diagnostics': l:diagnostics,
                \ }
    call ollama#edit#SubmitMakeResult(a:request_id, l:result)
endfunction

function! ollama#edit#RunCheck(request_id, ...) abort
    try
        let l:checker = get(g:, 'ollama_edit_checker', {})
        if type(l:checker) != v:t_dict || type(get(l:checker, 'command', v:null)) != v:t_list
            throw 'no valid checker is configured for this filetype'
        endif
        for l:argument in l:checker.command
            if type(l:argument) != v:t_string || empty(l:argument)
                throw 'checker command must be a list of non-empty strings'
            endif
        endfor
        let l:arguments = a:0 > 0 && type(a:1) == v:t_dict ? a:1 : {}
        let l:relative = get(l:arguments, 'path', '')
        if empty(l:relative)
            let l:relative = fnamemodify(bufname(s:bufnr), ':.')
        endif
        if empty(l:relative) || l:relative =~# '^\.\.[\\/]\|[\\/]\.\.[\\/]\|[\\/]\.\.$' || l:relative =~# '^/' || l:relative =~# '^[A-Za-z]:[\\/]'
            throw 'checker path must be a project-relative file path'
        endif
        let l:path = simplify(g:ollama_edit_cwd .. '/' .. l:relative)
        if getftype(l:path) ==# 'link' || !filereadable(l:path) || isdirectory(l:path)
            throw 'checker path must be an existing regular file'
        endif
        let l:command = []
        for l:argument in l:checker.command
            call add(l:command, substitute(l:argument, '{path}', escape(l:relative, '\&'), 'g'))
        endfor
        if !executable(l:command[0])
            throw 'checker executable was not found: ' .. l:command[0]
        endif
        let l:state = {'output': [], 'errorformat': get(l:checker, 'errorformat', '%f:%l:%c: %m')}
        let l:options = {
                    \ 'cwd': g:ollama_edit_cwd,
                    \ 'out_cb': function('s:CollectMakeOutput', [l:state]),
                    \ 'err_cb': function('s:CollectMakeOutput', [l:state]),
                    \ 'exit_cb': function('s:FinishCheck', [a:request_id, l:state]),
                    \ }
        let l:wrapped = s:SandboxWrap(l:command, [])
        if !s:ConfirmSandbox('vim-check', l:wrapped)
            call ollama#edit#SubmitMakeResult(a:request_id, {'ok': v:false, 'message': 'sandboxed vim-check cancelled by user', 'output': '', 'diagnostics': []})
            return
        endif
        let l:job = job_start(l:wrapped, l:options)
        if type(l:job) == v:t_number && l:job == -1
            throw 'failed to start configured checker'
        endif
    catch
        call ollama#edit#SubmitMakeResult(a:request_id, {'ok': v:false, 'message': 'checker failed: ' .. v:exception, 'output': '', 'diagnostics': []})
    endtry
endfunction

function! s:ExecuteDecisionFile() abort
    return g:ollama_edit_cwd .. '/.ollama-execute.json'
endfunction

function! s:LoadExecuteDecisions() abort
    let l:file = s:ExecuteDecisionFile()
    if !filereadable(l:file) || getftype(l:file) ==# 'link'
        return {}
    endif
    try
        let l:decisions = json_decode(join(readfile(l:file), "\n"))
        return type(l:decisions) == v:t_dict ? l:decisions : {}
    catch
        return {}
    endtry
endfunction

function! s:SaveExecuteDecisions(decisions) abort
    let l:file = s:ExecuteDecisionFile()
    if getftype(l:file) ==# 'link'
        throw 'execute decision file must not be a symbolic link'
    endif
    call writefile([json_encode(a:decisions)], l:file, 's')
endfunction

function! s:BubblewrapDiagnostic(output) abort
    for l:line in split(a:output, "\n")
        if l:line =~? '^\s*\%(bwrap\|bubblewrap\)\s*:'
            return l:line
        endif
    endfor
    return ''
endfunction

function! s:FinishExecute(request_id, state, job, status) abort
    let a:state.finished = v:true
    if a:state.timeout_timer != -1
        call timer_stop(a:state.timeout_timer)
    endif
    if a:state.kill_timer != -1
        call timer_stop(a:state.kill_timer)
    endif
    let l:output = join(a:state.output, "\n")
    let l:timed_out = get(a:state, 'timed_out', v:false)
    let l:sandboxed = get(a:state, 'sandboxed', v:false)
    let l:label = l:sandboxed ? 'Sandboxed execution' : 'Execution'
    let l:bwrap_diagnostic = l:sandboxed && a:status != 0 ? s:BubblewrapDiagnostic(l:output) : ''
    let l:readonly_paths = get(a:state, 'readonly_paths', [])
    let l:policy = l:sandboxed
                \ ? 'network access ' .. (get(a:state, 'network_allowed', v:false) ? 'enabled' : 'disabled')
                \ .. '; external read-only paths: ' .. (empty(l:readonly_paths) ? 'none' : join(l:readonly_paths, ', '))
                \ : ''
    let l:failure_kind = ''
    if a:status != 0 && !l:timed_out
        if !empty(l:bwrap_diagnostic)
            let l:failure_kind = 'bubblewrap'
            let l:message = 'bubblewrap failed before the executable started: ' .. l:bwrap_diagnostic .. ' (' .. l:policy .. ')'
        elseif l:sandboxed && !empty(l:output)
            let l:failure_kind = 'command'
            let l:message = 'sandboxed command exited with an error; the output below is from the executable, not bubblewrap (' .. l:policy .. ')'
        elseif l:sandboxed
            let l:failure_kind = 'unknown'
            let l:message = 'sandboxed command exited without diagnostic output; bubblewrap failure could not be confirmed (' .. l:policy .. ')'
        else
            let l:failure_kind = 'command'
            let l:message = 'command failed'
        endif
    else
        let l:message = l:timed_out ? tolower(l:label) .. ' timed out and was terminated' : a:status == 0 ? tolower(l:label) .. ' completed successfully' : tolower(l:label) .. ' failed'
    endif
    let l:result = {
                \ 'ok': a:status == 0,
                \ 'message': l:message .. ' (Process exited with exit code ' .. a:status .. ')',
                \ 'output': l:output,
                \ 'exit_code': a:status,
                \ 'failure_kind': l:failure_kind,
                \ 'sandbox_policy': l:sandboxed ? {'network_allowed': get(a:state, 'network_allowed', v:false), 'readonly_paths': l:readonly_paths} : {},
                \ 'decision': get(a:state, 'decision', 'allowed'),
                \ }
    call ollama#edit#SubmitMakeResult(a:request_id, l:result)
endfunction

function! s:SandboxProcessTree(pid) abort
    let l:children = []
    let l:file = '/proc/' .. a:pid .. '/task/' .. a:pid .. '/children'
    if filereadable(l:file)
        for l:child in split(join(readfile(l:file), ' '))
            if l:child =~# '^\d\+$'
                let l:children += s:SandboxProcessTree(str2nr(l:child)) + [l:child]
            endif
        endfor
    endif
    return l:children
endfunction

function! s:SignalSandboxProcess(job, signal) abort
    let l:info = job_info(a:job)
    let l:pid = get(l:info, 'process', 0)
    if l:pid <= 0
        return
    endif
    let l:pids = s:SandboxProcessTree(l:pid)
    if a:signal ==# 'term'
        call filter(l:pids, 's:SandboxProcessName(v:val) !=# "bwrap"')
    endif
    if a:signal ==# 'kill'
        let l:pids += [string(l:pid)]
    endif
    if !empty(l:pids)
        call system('/bin/kill -' .. a:signal .. ' ' .. join(l:pids, ' '))
    endif
endfunction

function! s:SandboxProcessName(pid) abort
    let l:file = '/proc/' .. a:pid .. '/comm'
    return filereadable(l:file) ? get(readfile(l:file), 0, '') : ''
endfunction

function! ollama#edit#RunExecute(request_id, arguments) abort
    try
        if type(a:arguments) != v:t_dict || type(get(a:arguments, 'path', v:null)) != v:t_string || type(get(a:arguments, 'arguments', v:null)) != v:t_list
            throw 'execute tool requires a path and argument list'
        endif
        let l:relative = a:arguments.path
        " The tool schema uses project-relative cwd values; an omitted cwd
        " means the current project directory, represented as '.'.
        let l:execute_cwd = get(a:arguments, 'cwd', '.')
        let l:timeout = get(a:arguments, 'timeout', 30)
        let l:kill_timeout = get(a:arguments, 'kill_timeout', 3)
        if type(l:timeout) != v:t_number || l:timeout < 0
            throw 'execute timeout must be a non-negative number of seconds'
        endif
        if type(l:kill_timeout) != v:t_number || l:kill_timeout < 0
            throw 'execute kill_timeout must be a non-negative number of seconds'
        endif
        if type(l:execute_cwd) != v:t_string || empty(l:execute_cwd) || l:execute_cwd =~# '\.\.[\\/]\|^[A-Za-z]:[\\/]\|^/'
            throw 'execute cwd must be project-relative and remain below the current directory'
        endif
        if empty(l:relative) || l:relative =~# '^[A-Za-z]:[\\/]'
            throw 'execute path must be a non-empty Unix path'
        endif
        let l:is_absolute = l:relative =~# '^/'
        let l:canonical_project = simplify(resolve(fnamemodify(g:ollama_edit_cwd, ':p')))
        if l:canonical_project !=# '/'
            let l:canonical_project = substitute(l:canonical_project, '/\+$', '', '')
        endif
        let l:path = simplify(resolve(fnamemodify(l:is_absolute ? l:relative : l:canonical_project .. '/' .. l:relative, ':p')))
        let l:is_project_path = l:path ==# l:canonical_project
                    \ || (l:canonical_project ==# '/' ? l:path =~# '^/'
                                \ : stridx(l:path, l:canonical_project .. '/') == 0)
        let l:is_project_executable = l:is_project_path && getftype(l:path) ==# 'file'
                    \ && executable(l:path)
        let l:execute_cwd = simplify(g:ollama_edit_cwd .. '/' .. l:execute_cwd)
        if getftype(l:execute_cwd) ==# 'link' || !isdirectory(l:execute_cwd)
            throw 'execute cwd must be an existing project directory'
        endif
        if l:is_project_path && !l:is_project_executable
                    \ && (l:is_absolute || l:relative =~# '[\\/]')
            throw 'project executable not found'
        endif
        if l:is_project_executable && !get(g:, 'ollama_execute_allow_project_executables', v:false)
            throw 'project executables are disabled; set g:ollama_execute_allow_project_executables to v:true'
        endif
        if !l:is_project_path && l:relative =~# '[\\/]' && !l:is_absolute
            throw 'execute path resolves outside the current project'
        endif
        if l:is_absolute && !l:is_project_executable && !get(g:, 'ollama_bwrap_enabled', v:false)
            throw 'absolute system paths require bubblewrap and an execute allowlist entry'
        endif
        if get(g:, 'ollama_bwrap_enabled', v:false) && (l:is_absolute || l:relative !~# '[\\/]')
                    \ && !l:is_project_executable
            let l:path = l:is_absolute ? resolve(l:path) : exepath(l:relative)
        endif
        if get(g:, 'ollama_bwrap_enabled', v:false) && !l:is_project_executable
                    \ && l:path !~# '^/usr/\|^/bin/\|^/sbin/\|^/lib/\|^/lib64/'
            throw 'absolute path is outside the sandbox system paths'
        endif
        if !l:is_project_executable
            let l:allowlist = get(g:, 'ollama_execute_allowlist', [])
            if type(l:allowlist) != v:t_list
                throw 'ollama_execute_allowlist must be a list of absolute executable paths'
            endif
            let l:allowed = v:false
            for l:allowed_path in l:allowlist
                if type(l:allowed_path) == v:t_string && l:allowed_path =~# '^/'
                            \ && resolve(l:allowed_path) ==# resolve(l:path)
                    let l:allowed = v:true
                    break
                endif
            endfor
            if !l:allowed
                throw 'system executable is not in g:ollama_execute_allowlist'
            endif
        endif
        let l:network_allowed = get(g:, 'ollama_bwrap_network', v:false)
        let l:network_allowlist = get(g:, 'ollama_bwrap_network_allowlist', [])
        if type(l:network_allowlist) != v:t_list
            throw 'ollama_bwrap_network_allowlist must be a list of absolute executable paths'
        endif
        for l:allowed_path in l:network_allowlist
            if type(l:allowed_path) == v:t_string && l:allowed_path =~# '^/'
                        \ && resolve(l:allowed_path) ==# resolve(l:path)
                let l:network_allowed = v:true
                break
            endif
        endfor
        if empty(l:path) || getftype(l:path) ==# 'link' || !filereadable(l:path) || !executable(l:path) || isdirectory(l:path)
            throw 'execute path must be an executable regular file'
        endif
        for l:argument in a:arguments.arguments
            if type(l:argument) != v:t_string
                throw 'execute arguments must be a list of strings'
            endif
        endfor

        let l:sandboxed = get(g:, 'ollama_bwrap_enabled', v:false)
        let l:decision = 'allowed'
        if !l:sandboxed
            let l:key = fnamemodify(l:path, ':.')
            let l:decisions = s:LoadExecuteDecisions()
            if get(l:decisions, l:key, '') !=# 'always'
                call ollama#edit#AppendProgress('Waiting for execution confirmation')
                let l:choice = confirm('Execute ' .. l:key .. '?', "Allow &Once\nAllow &Always\n&Cancel", 3)
                if l:choice == 3 || l:choice == 0
                    call ollama#edit#SubmitMakeResult(a:request_id, {'ok': v:false, 'message': 'execution cancelled by user', 'cancelled': v:true, 'decision': 'canceled', 'output': []})
                    return
                endif
                if l:choice == 1
                    let l:decision = 'allowed_once'
                elseif l:choice == 2
                    let l:decision = 'allowed_always'
                    let l:decisions[l:key] = 'always'
                    call s:SaveExecuteDecisions(l:decisions)
                endif
            else
                let l:decision = 'allowed_always'
            endif
        else
            let l:decision = 'sandboxed'
        endif
        let l:state = {
                    \ 'output': [],
                    \ 'sandboxed': l:sandboxed,
                    \ 'finished': v:false,
                    \ 'timed_out': v:false,
                    \ 'timeout_timer': -1,
                    \ 'kill_timer': -1,
                    \ 'kill_timeout': l:kill_timeout,
                    \ 'network_allowed': l:network_allowed,
                    \ 'readonly_paths': get(g:, 'ollama_bwrap_readonly_paths', []),
                    \ 'decision': l:decision,
                    \ }
        let l:options = {
                    \ 'cwd': l:execute_cwd,
                    \ 'out_cb': function('s:CollectMakeOutput', [l:state]),
                    \ 'err_cb': function('s:CollectMakeOutput', [l:state]),
                    \ 'exit_cb': function('s:FinishExecute', [a:request_id, l:state]),
                    \ }
        let l:command = [l:path] + a:arguments.arguments
        let l:execute_command = copy(l:command)
        if l:sandboxed
            let l:write_paths = get(g:, 'ollama_bwrap_execute_allow_project_write', v:false) ? ['.'] : []
            let l:command = s:SandboxWrap(l:command, l:write_paths, l:execute_cwd, l:network_allowed)
            if !s:ConfirmSandbox('execute', l:command, l:execute_command, !l:is_project_executable, l:network_allowed)
                call ollama#edit#SubmitMakeResult(a:request_id, {'ok': v:false, 'message': 'sandboxed execute cancelled by user', 'output': '', 'decision': 'canceled'})
                return
            endif
        endif
        let l:job = job_start(l:command, l:options)
        if type(l:job) == v:t_number && l:job == -1
            throw 'failed to start executable'
        endif
        let l:state.timeout_timer = timer_start(float2nr(l:timeout * 1000),
                    \ {-> s:TimeoutExecute(a:request_id, l:state, l:job)})
    catch
        call ollama#edit#SubmitMakeResult(a:request_id, {'ok': v:false, 'message': 'execute failed: ' .. v:exception, 'output': []})
    endtry
endfunction

function! s:TimeoutExecute(request_id, state, job) abort
    if a:state.finished || job_status(a:job) ==# 'dead'
        return
    endif
    let a:state.timed_out = v:true
    call ollama#edit#AppendProgress('Terminating process...')
    if get(a:state, 'sandboxed', v:false)
        call s:SignalSandboxProcess(a:job, 'term')
    else
        call job_stop(a:job, 'term')
    endif
    let a:state.kill_timer = timer_start(float2nr(a:state.kill_timeout * 1000),
                \ {-> s:KillExecute(a:request_id, a:state, a:job)})
endfunction

function! s:KillExecute(request_id, state, job) abort
    if !a:state.finished
        call ollama#edit#AppendProgress('Process did not terminate in time. Killing it ...')
        if get(a:state, 'sandboxed', v:false)
            call s:SignalSandboxProcess(a:job, 'kill')
        else
            call job_stop(a:job, 'kill')
        endif
    endif
endfunction

function! ollama#edit#EditCodeDone(status, ...) abort
    call s:CloseProgress()
    let g:edit_in_progress = 0
    let g:ollama_task_topic = ''
    redrawstatus

    if s:resume_conversation_insert && bufexists(s:conversation_bufnr)
        let s:resume_conversation_insert = v:false
        if win_gotoid(s:conversation_winid)
            startinsert
            if mode(1) ==# 'n'
                call feedkeys('a', 'n')
            endif
            call timer_start(0, function('s:RedrawStatusAfterModeChange'))
        endif
    endif

    if a:status ==# 'Done'
        echo 'OllamaEdit completed.'
    elseif a:status ==# 'Cancelled'
        echo 'OllamaEdit cancelled.'
    else
        let l:error = a:0 > 0 && !empty(a:1) ? a:1 : 'Unknown editing error'
        echohl ErrorMsg
        echom 'OllamaEdit: ' .. l:error
        echohl None
    endif
    redraw!
endfunction

function! ollama#edit#PromptEntered(text) abort
    if empty(a:text)
        return
    endif
    if get(b:, 'ollama_internal_update', v:false)
        return
    endif
    let s:resume_conversation_insert = v:true
    stopinsert
    call s:AddPromptToHistory(a:text)
    let b:ollama_edit_prompt_completion = {}
    if g:edit_in_progress
        call ollama#edit#AppendProgress('An OllamaEdit request is already running.')
        return
    endif
    if !win_gotoid(s:source_winid) || !bufexists(s:bufnr)
        echoerr 'OllamaEdit: source buffer is no longer available'
        return
    endif
    if s:session_mode ==# 'plan'
        let l:code = s:session_range_mode ? getline(s:firstline, s:lastline) : []
        call s:StartEditSession(a:text, l:code, &filetype, {
                    \ 'range_mode': s:session_range_mode,
                    \ 'mode': 'plan',
                    \ 'filename': fnamemodify(expand('%:p'), ':.') ,
                    \ 'start_line': s:firstline,
                    \ 'end_line': s:lastline,
                    \ 'continue_history': v:true,
                    \ })
    elseif s:session_explain_mode
        call ollama#edit#ExplainCode(s:firstline, s:lastline, v:true, a:text)
    elseif s:session_range_mode
        call s:EditCodeRange(a:text, s:firstline, s:lastline, v:true)
    else
        call s:EditWorkspace(a:text, v:true)
    endif
endfunction

function! ollama#edit#Interrupt(...) abort
    python3 << EOF
import CodeEditor
CodeEditor.cancel_edit()
EOF
    call ollama#edit#AppendProgress('Cancelling OllamaEdit...')
endfunction

function! ollama#edit#UpdateProgress(timer) abort
    python3 << EOF
import json
import vim

def vim_json(value):
    # Keep supplementary Unicode characters intact when Vim parses the command.
    return json.dumps(value, ensure_ascii=False)

try:
    events = CodeEditor.get_progress_events()
    start = int(vim.eval('g:ollama_edit_progress_index'))
    for event in events[start:]:
        if event.get('type') != 'thinking':
            vim.command('let s:thinking_line = 0')
        if event.get('text', '').startswith('Waiting for model response'):
            vim.command('call ollama#edit#StartSpinner(' + vim_json(event.get('text', '')) + ')')
        else:
            failed = event.get('fold_status') == 'FAILED' or event.get('text', '').startswith('Error:')
            vim.command('call ollama#edit#StopSpinner(' + str(0 if failed else 1) + ')')

        if event.get('type') == 'thinking':
            vim.command('call ollama#edit#AppendThinking(' + vim_json(event.get('text', '')) + ')')
        elif not event.get('diagnostic') and not event.get('fold') and not event.get('fold_append'):
            vim.command('call ollama#edit#AppendProgress(' + vim_json(event.get('text', '')) + ')')
        if event.get('text', '').startswith('Waiting for model response'):
            vim.command('call ollama#edit#ShowSpinner()')
        if event.get('type') == 'context_usage':
            vim.command('let g:ollama_context_status = ' + vim_json(event.get('text', '')))
            vim.command('let g:ollama_context_used_tokens = ' + str(int(event.get('used_tokens', -1))))
            vim.command('let g:ollama_context_limit_tokens = ' + str(int(event.get('context_limit', -1))))
            vim.command('let g:ollama_context_percentage = ' + str(int(event.get('percentage', -1))))
            vim.command('redrawstatus')
        if event.get('type') == 'task_topic':
            topic = event.get('topic', '') if event.get('status') == 'active' else ''
            vim.command('let g:ollama_task_topic = ' + vim_json(topic))
            vim.command('redrawstatus')
        if event.get('type') == 'make_request':
            arguments = event.get('arguments', {}).get('arguments', '')
            vim.command('call ollama#edit#RunMake(' + vim_json(event['request_id']) + ', ' + vim_json(arguments) + ')')
        if event.get('type') == 'check_request':
            vim.command('call ollama#edit#RunCheck(' + vim_json(event['request_id']) + ', ' + vim_json(event.get('arguments', {})) + ')')
        if event.get('type') == 'execute_request':
            vim.command('call ollama#edit#RunExecute(' + vim_json(event['request_id']) + ', ' + vim_json(event.get('arguments', {})) + ')')
        if event.get('type') == 'todo_request':
            vim.command('call ollama#todo#Write(' + vim_json(event['request_id']) + ', ' + vim_json(event.get('arguments', {})) + ')')
        if event.get('type') == 'memory_request':
            vim.command('call ollama#edit#ConfirmMemory(' + vim_json(event['request_id']) + ', ' + vim_json(event.get('target', 'memory')) + ', ' + vim_json(event.get('arguments', {})) + ')')
        if event.get('type') == 'skill_manage_request':
            vim.command('call ollama#edit#ConfirmSkillManage(' + vim_json(event['request_id']) + ', ' + vim_json(event.get('scope', 'project')) + ', ' + vim_json(event.get('arguments', {})) + ')')
        if event.get('type') == 'question_request':
            payload = vim_json(event.get('arguments', {}))
            vim.command('call ollama#edit#ShowQuestion(' + vim_json(event['request_id']) + ', json_decode(' + vim_json(payload) + '))')
        if event.get('fold'):
            vim.command('call ollama#edit#AppendDiagnostic(' + vim_json(event.get('fold_title', event.get('tool', 'tool'))) + ', ' + vim_json(event.get('text', '')) + ')')
        if event.get('fold_append'):
            vim.command('call ollama#edit#AppendDiagnostic(' + vim_json(event.get('fold_title', event['fold_append'])) + ', ' + vim_json(event.get('fold_content', event.get('text', ''))) + ', 1, ' + vim_json(event.get('fold_status', '')) + ')')
        if event.get('diagnostic'):
            diagnostic = event['diagnostic']
            vim.command('call ollama#edit#AppendDiagnostic(' + vim_json(diagnostic.get('title', 'tool output')) + ', ' + vim_json(diagnostic.get('content', '')) + ')')
        if event.get('tool') in ('create_file', 'create_folder', 'delete_file', 'delete_folder') and event.get('path'):
            vim.command('call ollama#edit#RefreshNERDTree()')
        if event.get('tool') in ('create_file', 'insert_lines', 'delete_lines', 'replace_lines', 'write_file', 'chmod') and event.get('path'):
            vim.command('call ollama#edit#ShowFile(' + vim_json(event['path']) + ')')
    vim.command('let g:ollama_edit_progress_index = ' + str(len(events)))

    result, operations, error = CodeEditor.get_job_status()
    if result != 'InProgress':
        if result == 'Done' and operations:
            bufnr = int(vim.eval('g:ollama_edit_bufnr'))
            firstline = int(vim.eval('g:ollama_edit_firstline'))
            lastline = int(vim.eval('g:ollama_edit_lastline'))
            expected_tick = int(vim.eval('g:ollama_edit_changedtick'))
            current_tick = int(vim.eval(f'getbufvar({bufnr}, "changedtick")'))
            if current_tick != expected_tick:
                result = 'Error'
                error = 'buffer changed while OllamaEdit was running'
            else:
                changed_ranges = CodeEditor.apply_operations(bufnr, firstline, lastline, operations)
                vim.command('call ollama#edit#StripTrailingWhitespace(' + str(bufnr) + ', ' + vim_json(changed_ranges) + ')')
                vim.command('call ollama#edit#ShowChanges(' + vim_json(changed_ranges) + ')')
        vim.command('call ollama#edit#EditCodeDone(' + vim_json(result) + ', ' + vim_json(error or '') + ')')
except Exception as exception:
    vim.command('call ollama#edit#EditCodeDone("Error", ' + vim_json(str(exception)) + ')')
EOF
    call s:Spin()
endfunction

function! s:StartEditSession(request, code, filetype, settings) abort
    if g:edit_in_progress
        echo 'An OllamaEdit request is already running.'
        return
    endif

    let s:bufnr = bufnr('%')
    let s:firstline = get(a:settings, 'start_line', 1)
    let s:lastline = get(a:settings, 'end_line', line('$'))
    let s:session_range_mode = get(a:settings, 'range_mode', v:true)
    let s:session_explain_mode = get(a:settings, 'explain_mode', v:false)
    let s:session_mode = get(a:settings, 'mode', get(g:, 'ollama_edit_mode', 'build'))
    let g:ollama_edit_bufnr = s:bufnr
    let g:ollama_edit_firstline = s:firstline
    let g:ollama_edit_lastline = s:lastline
    let g:ollama_edit_changedtick = b:changedtick
    let g:ollama_edit_cwd = getcwd()
    let g:ollama_context_status = ''
    let g:ollama_context_used_tokens = -1
    let g:ollama_context_limit_tokens = -1
    let g:ollama_context_percentage = -1
    let g:ollama_task_topic = ''
    let g:ollama_edit_checker = get(a:settings, 'checker', {})

    let l:is_openai = g:ollama_edit_provider =~# '^openai'
    let l:session_settings = {
                \ 'url': l:is_openai ? g:ollama_openai_baseurl : g:ollama_host,
                \ 'provider': g:ollama_edit_provider,
                \ 'model': g:ollama_edit_model,
                \ 'options': g:ollama_edit_options,
                \ 'credentialname': l:is_openai ? g:ollama_openai_credentialname : g:ollama_ollama_credentialname,
                \ 'cwd': getcwd(),
                \ 'continue_history': get(a:settings, 'continue_history', v:false),
                 \ 'instructions': get(g:, 'ollama_edit_instructions', ''),
                 \ 'enable_memory': get(g:, 'ollama_enable_memory', v:true),
                 \ 'enable_skills': get(g:, 'ollama_enable_skills', v:true),
                   \ 'enable_self_optimization': get(g:, 'ollama_enable_self_optimization', v:true),
                   \ 'self_optimization_review_interval': get(g:, 'ollama_self_optimization_review_interval', 15),
                   \ 'self_optimization_autoconfirm': get(g:, 'ollama_self_optimization_autoconfirm', v:false),
                   \ 'enable_autocompact': get(g:, 'ollama_enable_autocompact', v:true),
                  \ 'enable_subagents': get(g:, 'ollama_enable_subagents', v:true),
                   \ 'autocompact_threshold': get(g:, 'ollama_autocompact_threshold', 0.8),
                   \ 'autocompact_summary_max_chars': get(g:, 'ollama_autocompact_summary_max_chars', 4000),
                   \ 'provider_context_limit': get(g:, 'ollama_autocompact_context_limit', 32768),
                 \ 'use_agents_md_file': get(g:, 'ollama_use_agents_md_file', v:true),
                 \ 'use_claude_md_file': get(g:, 'ollama_use_claude_md_file', v:true),
                \ 'stop_on_error': get(g:, 'ollama_stop_on_error', v:false),
                \ 'show_llm_request': get(g:, 'ollama_show_llm_request', v:false),
                \ 'show_thinking': get(g:, 'ollama_edit_show_thinking', v:false),
                \ 'reasoning_effort': get(g:, 'ollama_edit_reasoning_effort', ''),
                \ 'max_operations': get(g:, 'ollama_edit_max_operations', 64),
                \ 'mode': get(g:, 'ollama_edit_mode', 'build'),
                \ 'extract_max_size': get(g:, 'ollama_extract_max_size', 100 * 1024 * 1024),
                \ 'sandbox_system_tools': get(g:, 'ollama_bwrap_enabled', v:false),
                \ 'execute_allowlist': get(g:, 'ollama_execute_allowlist', []),
                \ 'execute_allow_project_executables': get(g:, 'ollama_execute_allow_project_executables', v:false),
                \ }
    let l:session_settings = extend(l:session_settings, a:settings)
    let l:code_json = json_encode(a:code)
    let l:settings_json = json_encode(l:session_settings)
    let l:request_json = json_encode(a:request)
    let l:filetype_json = json_encode(a:filetype)
    let l:log_level = ollama#logger#PythonLogLevel(g:ollama_debug)

    let g:edit_in_progress = 1
    let g:ollama_edit_progress_index = 0
    let s:source_winid = win_getid()
    call s:PrepareConversation(a:request)

    python3 << EOF
import json
import vim

request = json.loads(vim.eval('l:request_json'))
code = json.loads(vim.eval('l:code_json'))
filetype = json.loads(vim.eval('l:filetype_json'))
settings = json.loads(vim.eval('l:settings_json'))
CodeEditor.SetLogLevel(int(vim.eval('l:log_level')))
CodeEditor.start_vim_edit_code(request, code, filetype, settings)
EOF

    let s:timer = timer_start(100, {-> ollama#edit#UpdateProgress(0)}, {'repeat': -1})
endfunction

function! s:EditCodeRange(request, start_line, end_line, ...) abort
    let l:settings = {
                \ 'range_mode': v:true,
                \ 'filename': fnamemodify(expand('%:p'), ':.') ,
                \ 'start_line': a:start_line,
                \ 'end_line': a:end_line,
                \ 'continue_history': a:0 > 0 ? a:1 : v:false,
                \ }
    call s:StartEditSession(a:request, getline(a:start_line, a:end_line), &filetype, l:settings)
endfunction

function! s:EditWorkspace(request, ...) abort
    let l:settings = {'range_mode': v:false, 'continue_history': a:0 > 0 ? a:1 : v:false}
    if a:0 > 0 && type(a:1) == v:t_dict
        let l:settings = extend(l:settings, a:1)
    endif
    call s:StartEditSession(a:request, [], '', l:settings)
endfunction

function! s:StartInteractivePrompt(start_line, end_line, range_count) abort
    let s:bufnr = bufnr('%')
    let s:firstline = a:start_line
    let s:lastline = a:end_line
    let s:session_range_mode = a:range_count > 0
    let s:session_explain_mode = v:false
    let s:session_mode = get(g:, 'ollama_edit_mode', 'build')
    let s:source_winid = win_getid()
    call s:OpenConversation('')
    call cursor(line('$'), 1)
    startinsert
endfunction

function! ollama#edit#EditCode(request) range abort
    call s:EditCodeRange(a:request, a:firstline, a:lastline)
endfunction

function! ollama#edit#ExplainCode(start_line, end_line, ...) abort
    let l:request = a:0 > 1 ? a:2 : 'Explain the selected code. You can inspect related files when relevant, but avoid this if not needed.'
    let l:settings = {
                \ 'range_mode': v:true,
                \ 'explain_mode': v:true,
                \ 'filename': fnamemodify(expand('%:p'), ':.'),
                \ 'start_line': a:start_line,
                \ 'end_line': a:end_line,
                \ 'continue_history': a:0 > 0 ? a:1 : v:false,
                \ }
    call s:StartEditSession(
                \ l:request,
                \ getline(a:start_line, a:end_line), &filetype, l:settings)
endfunction

function! ollama#edit#EditCommand(request, start_line, end_line, range_count) abort
    if empty(a:request)
        call s:StartInteractivePrompt(a:start_line, a:end_line, a:range_count)
        return
    endif
    if a:range_count == 0
        call s:EditWorkspace(a:request)
    else
        call s:EditCodeRange(a:request, a:start_line, a:end_line)
    endif
endfunction

function! s:RunInitialMake() abort
    silent doautocmd <nomodeline> QuickFixCmdPre make
    if &autowrite || &autowriteall
        silent wall
    endif
    let l:cwd = getcwd()
    let l:efm = &errorformat
    let l:command = substitute(&makeprg, '\$\*', '', 'g')
    if exists('*expandcmd')
        let l:command = expandcmd(l:command)
    endif
    let l:old_info = getenv('VIM_OLLAMA_MK_INFO')
    try
        call setenv('VIM_OLLAMA_MK_INFO', '1')
        " Unlike :make's default shellpipe (tee), systemlist preserves the
        " build command's exit status and captures output for a raw fallback.
        let l:output = systemlist(l:command)
        let l:status = v:shell_error
    finally
        call setenv('VIM_OLLAMA_MK_INFO', l:old_info)
    endtry
    let l:build = s:MakeDiagnostics(l:output, l:cwd, l:efm)
    let l:build.status = l:status
    silent doautocmd <nomodeline> QuickFixCmdPost make
    return l:build
endfunction

function! ollama#edit#QuickFix() abort
    let l:filetype = &filetype
    let l:compiled = index(['c', 'cpp', 'objc', 'objcpp', 'rust'], l:filetype) >= 0
    let l:checker = get(get(g:, 'ollama_quickfix_checkers', {}), l:filetype, {})
    let l:build_output = ''
    let l:check_status = -1
    if l:compiled
        try
            " Run the initial build before starting the worker so its first prompt
            " already contains the current diagnostics.
            let l:build = s:RunInitialMake()
            let l:check_status = l:build.status
            let l:diagnostics = []
            for l:item in l:build.diagnostics
                let l:location = l:item.filename
                if l:item.lnum > 0
                    let l:location ..= ':' .. l:item.lnum
                    if l:item.col > 0
                        let l:location ..= ':' .. l:item.col
                    endif
                endif
                call add(l:diagnostics, empty(l:location) ? l:item.text : l:location .. ': ' .. l:item.text)
            endfor
            if l:build.status != 0
                call insert(l:diagnostics, printf('Build exited with status %d.', l:build.status))
                if l:build.errors == 0 && !empty(l:build.output)
                    call add(l:diagnostics, l:build.output)
                endif
            elseif !empty(l:diagnostics)
                let l:check_status = 1
            endif
            let l:build_output = join(l:diagnostics, "\n")
            redraw!
        catch
            let l:check_status = -1
            let l:build_output = 'Vim makeprg failed: ' .. v:exception
        endtry
    elseif type(l:checker) == v:t_dict && type(get(l:checker, 'command', v:null)) == v:t_list
        try
            let l:relative = fnamemodify(expand('%:p'), ':.')
            if empty(l:relative) || l:relative =~# '^\.\.[\\/]\|[\\/]\.\.[\\/]\|[\\/]\.\.$'
                throw 'current buffer is outside the checker workspace'
            endif
            let l:checker_command = []
            for l:argument in l:checker.command
                call add(l:checker_command, substitute(l:argument, '{path}', escape(l:relative, '\&'), 'g'))
            endfor
            if empty(l:checker_command) || !executable(l:checker_command[0])
                throw 'checker executable was not found: ' .. (empty(l:checker_command) ? '[none]' : l:checker_command[0])
            endif
            let l:build_output = join(systemlist(l:checker_command), "\n")
            let l:check_status = v:shell_error
            call setqflist([], 'r', {'lines': split(l:build_output, "\n", v:true), 'efm': get(l:checker, 'errorformat', '%f:%l:%c: %m')})
            redraw!
        catch
            let l:build_output = 'Checker failed: ' .. v:exception
            let l:check_status = -1
        endtry
        if l:check_status == -1
            echo l:build_output
            redraw!
            return
        endif
    else
        let l:build_output = 'No checker is configured for filetype ' .. (empty(l:filetype) ? '[unknown]' : l:filetype) .. '.'
    endif

    if l:check_status == 0
        call s:OpenConversation('No errors, nothing to fix.')
        return
    endif

    let l:report = l:build_output
    if empty(l:report)
        let l:report = l:compiled ? 'Vim makeprg completed without diagnostics.' : 'Checker completed without diagnostics.'
    endif
    let l:report = substitute(l:report, '\%x00', "\n", 'g')
    if l:compiled
        let l:prompt = "We are in Vim-Ollama AI assisted QuickFix mode to fix build issues.\n\n"
                    \ .. "Current build results from Vim makeprg:\n```\n" .. l:report .. "\n```\n\n"
                    \ .. 'Fix all reported errors and warnings using the supplied OllamaEdit tools. '
                    \ .. 'Repeat the build, diagnosis, and fix cycle until the build succeeds. '
                    \ .. 'Use `vim-make` tool to verify after making changes. '
                    \ .. 'Never use the execute tool for compiling. '
                    \ .. 'At the end, provide a concise summary of the changes made and the final build status.'
        call s:EditWorkspace(l:prompt, {'quickfix_mode': v:true})
    else
        let l:checker_name = type(l:checker) == v:t_dict && type(get(l:checker, 'command', v:null)) == v:t_list ? join(l:checker.command, ' ') : '[none]'
        let l:prompt = "We are in Vim-Ollama AI assisted QuickFix mode to fix script-language issues.\n\n"
                    \ .. "Current checker results from " .. l:checker_name .. ":\n```\n" .. l:report .. "\n```\n\n"
                    \ .. 'Fix all reported errors and warnings using the supplied OllamaEdit tools. '
                    \ .. 'Repeat the checker, diagnosis, and fix cycle until the checker succeeds. '
                    \ .. 'Use the `vim-check` tool after making changes. Do not use vim-make. '
                    \ .. 'At the end, provide a concise summary of the changes made and the final checker status.'
        call s:EditWorkspace(l:prompt, {'checker': l:checker, 'quickfix_checker': v:true})
    endif
endfunction

function! ollama#edit#InitAgents() abort
    let l:prompt_file = g:ollama_plugin_dir .. '/agents_prompt.md'
    if !filereadable(l:prompt_file)
        echoerr 'OllamaInitAgents: agents_prompt.md was not found'
        return
    endif
    call s:EditWorkspace(join(readfile(l:prompt_file), "\n"))
endfunction

function! ollama#edit#EditPrompt() range abort
    let l:prompt = input('Enter prompt: ', '', 'file')
    if !empty(l:prompt)
        call s:EditCodeRange(l:prompt, a:firstline, a:lastline)
    endif
endfunction
