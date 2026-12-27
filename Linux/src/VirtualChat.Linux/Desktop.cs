using System.Runtime.InteropServices;
using VirtualChat.Core;

namespace VirtualChat.Linux;

internal static class Desktop
{
    internal static bool Init()
    {
        if (Gtk.gtk_init_check(0,0) != 0) return true;
        Console.Error.WriteLine("GTK could not open a display. Use a Wayland/X11 session or --smoke."); return false;
    }

    private static void Style(nint window)
    {
        var css = Gtk.gtk_css_provider_new();
        Gtk.gtk_css_provider_load_from_data(css, """
            #composer { background: @theme_base_color; color: @theme_text_color; border: 1px solid alpha(@theme_text_color,.16); border-radius: 22px; }
            #composer entry, #composer button { background: transparent; color: @theme_text_color; border: none; box-shadow: none; }
            #composer button { border-radius: 16px; min-width: 30px; min-height: 30px; padding: 1px; }
            #composer button:hover { background: alpha(@theme_text_color,.08); }
            #composer button:disabled { opacity: .45; }
            #composer button#send { background: @theme_text_color; color: @theme_base_color; font-size: 18px; font-weight: bold; }
            """, -1, 0);
        Gtk.gtk_style_context_add_provider_for_screen(Gtk.gtk_widget_get_screen(window), css, 600);
        Gtk.g_object_unref(css);
    }

    private static void ChooseFile(nint window, ComposerDraft target)
    {
        var dialog = Gtk.gtk_file_chooser_native_new("添加 UTF-8 文本文件",window,0,"添加","取消");
        try
        {
            if (Gtk.gtk_native_dialog_run(dialog) != -3) return; // GTK_RESPONSE_ACCEPT
            var name = Gtk.gtk_file_chooser_get_filename(dialog);
            try
            {
                if (Marshal.PtrToStringUTF8(name) is string file) target.AddTextFile(file);
            }
            finally { Gtk.g_free(name); }
        }
        finally { Gtk.g_object_unref(dialog); }
    }

    internal static int Run(ConversationStore store, string path, bool smoke, bool initialized=false)
    {
        if (!initialized && !Init()) return 2;
        var window = Gtk.gtk_window_new(0);
        Gtk.gtk_window_set_title(window,"VirtualChat · Linux");
        Gtk.gtk_window_set_default_size(window,900,560);
        Style(window);
        var root = Gtk.gtk_box_new(0,18);
        Gtk.gtk_container_set_border_width(root,18);
        Gtk.gtk_container_add(window,root);
        static nint Pack(nint box, nint widget, bool grow=false)
        {
            Gtk.gtk_box_pack_start(box,widget,grow?1:0,grow?1:0,0);
            return widget;
        }
        static nint Button(nint box, string title, string hint)
        {
            var widget = Pack(box,Gtk.gtk_button_new_with_label(title));
            Gtk.gtk_widget_set_tooltip_text(widget,hint);
            Gtk.atk_object_set_name(Gtk.gtk_widget_get_accessible(widget),hint);
            return widget;
        }
        static string Text(nint widget) => Marshal.PtrToStringUTF8(Gtk.gtk_entry_get_text(widget)) ?? "";
        static bool Checked(nint widget) => Gtk.gtk_toggle_button_get_active(widget) != 0;
        static void Visible(nint widget, bool visible) => Gtk.gtk_widget_set_visible(widget,visible ? 1 : 0);

        var sidebar = Pack(root,Gtk.gtk_box_new(1,8));
        var column = Pack(root,Gtk.gtk_box_new(1,10),true);
        var header = Pack(column,Gtk.gtk_box_new(0,8));
        var mode = Pack(sidebar,Gtk.gtk_combo_box_text_new());
        Gtk.gtk_combo_box_text_append(mode,"chat","陪聊");
        Gtk.gtk_combo_box_text_append(mode,"work","工作区");
        Gtk.gtk_combo_box_set_active_id(mode,"chat");
        var select = Pack(header,Gtk.gtk_combo_box_text_new(),true);
        var create = Button(sidebar,"新建会话","新建本地会话");
        Pack(sidebar,Gtk.gtk_label_new(""),true);
        var footer = Pack(sidebar,Gtk.gtk_box_new(0,6));
        var settings = Button(footer,"设置","搜索设置");
        Pack(footer,Gtk.gtk_label_new(""),true);
        var badge = Button(footer,"","今日总用量");
        var popover = Gtk.gtk_popover_new(badge);
        Gtk.gtk_popover_set_position(popover,1); // GTK_POS_RIGHT
        var details = Gtk.gtk_box_new(1,8);
        Gtk.gtk_container_add(popover,details);
        Gtk.gtk_container_set_border_width(details,14);
        var totals = Pack(details,Gtk.gtk_label_new(""));
        var showDetails = Button(details,"查看用量明细","在设置中查看用量统计");
        var panel = Pack(column,Gtk.gtk_box_new(1,6));
        var search = Pack(panel,Gtk.gtk_entry_new());
        Gtk.gtk_entry_set_placeholder_text(search,"搜索设置");
        var options = new Dictionary<nint,string>();
        nint Option(string label, string keywords)
        {
            var toggle = Pack(panel,Gtk.gtk_check_button_new_with_label(label));
            Gtk.gtk_toggle_button_set_active(toggle,1);
            options.Add(toggle,label+" "+keywords);
            return toggle;
        }
        var wrap = Option("显示 · 自动换行","外观 wrap");
        var names = Option("显示 · 消息角色","头像 称呼 role");
        var enter = Option("输入 · 回车保存到本机","快捷键 Enter 发送");
        var usageText = Pack(panel,Gtk.gtk_label_new(""));
        options.Add(usageText,"用量统计 今日总用量 累积总用量 Token 消耗 API 服务商 模型 明细 usage");
        var usagePath = Path.Combine(Path.GetDirectoryName(path)!,"token-usage-v1.json");
        if (new FileInfo(usagePath).LinkTarget != null) throw new IOException("用量归档不能使用符号链接。");
        var usage = new UsageLedger(usagePath);
        void RefreshUsage()
        {
            var summary = usage.Read();
            var today = summary.Today.Sum(r => r.Tokens);
            string daily = $"今日总用量    {today:N0} Tokens";
            string cumulative = $"累积总用量    {summary.Cumulative.Sum(r => r.Tokens):N0} Tokens";
            Gtk.gtk_button_set_label(badge,$"▥  {today:N0}");
            Gtk.gtk_label_set_text(totals,$"{daily}\n{cumulative}");
            string notice = usage.StorageError ? "无法读取本地用量记录。" : "当前为本地模式，未连接 API。";
            Gtk.gtk_label_set_text(usageText,$"{daily}\n{UsageSummary.Breakdown(summary.Today)}\n" +
                $"{cumulative}\n{UsageSummary.Breakdown(summary.Cumulative)}\n{notice}");
        }
        RefreshUsage();
        var none = Pack(panel,Gtk.gtk_label_new("未找到设置"));
        var scroll = Pack(column,Gtk.gtk_scrolled_window_new(0,0),true);
        var view = Gtk.gtk_text_view_new();
        Gtk.gtk_text_view_set_editable(view,0);
        Gtk.gtk_text_view_set_wrap_mode(view,3);
        Gtk.gtk_container_add(scroll,view);
        var preview = Pack(column,Gtk.gtk_label_new(""));
        var composer = Pack(column,Gtk.gtk_box_new(1,6));
        Gtk.gtk_widget_set_name(composer,"composer");
        Gtk.gtk_container_set_border_width(composer,10);
        var remove = Button(composer,"","移除最后一个附件");
        var entry = Pack(composer,Gtk.gtk_entry_new());
        var row = Pack(composer,Gtk.gtk_box_new(0,5));
        var attach = Button(row,"＋","添加 UTF-8 文本文件");
        var memory = Button(row,"记忆","跨会话长期记忆尚未接入");
        var context = Button(row,"◯","上下文预览");
        Pack(row,Gtk.gtk_label_new(""),true);
        var model = Button(row,"仅本机  ⌄","此预览版未连接模型");
        var mic = Button(row,"🎙","语音输入尚未接入");
        foreach(var widget in new[]{memory,model,mic}) Gtk.gtk_widget_set_sensitive(widget,0);
        var add = Button(row,"↑","保存到本机会话");
        Gtk.gtk_widget_set_name(add,"send");
        var status = Pack(column,Gtk.gtk_label_new(""));

        var chat = store;
        ConversationStore? work = null;
        var drafts = new Dictionary<Guid,ComposerDraft>();
        var draft = new ComposerDraft();
        bool refreshing=false;
        void UpdateDraft()
        {
            draft.Text = Text(entry);
            Gtk.gtk_widget_set_sensitive(add,draft.CanSubmit ? 1 : 0);
            Visible(remove,draft.Files.Count > 0);
            if (draft.Files.LastOrDefault() is {} last)
                Gtk.gtk_button_set_label(remove,$"附件 {draft.Files.Count} · {TextElements.Take(last.DisplayName,32)}  ×");
            Visible(preview,false);
        }
        void Refresh()
        {
            refreshing=true;
            try
            {
                var selected = store.Selected;
                if (!drafts.TryGetValue(selected.Id,out var current)) drafts[selected.Id] = current = new();
                draft = current;
                Gtk.gtk_combo_box_text_remove_all(select);
                foreach(var c in store.Conversations) Gtk.gtk_combo_box_text_append(select,c.Id.ToString(),c.Title);
                Gtk.gtk_combo_box_set_active_id(select,selected.Id.ToString());
                bool showRole = Checked(names);
                string Format(ChatMessage m) => (showRole ? (m.Role=="user"?"你":"AI")+"：" : "") + m.Content +
                    string.Concat(m.Attachments.Select(a => "\n📎 "+a.DisplayName));
                Gtk.gtk_text_buffer_set_text(Gtk.gtk_text_view_get_buffer(view),string.Join("\n\n",selected.Messages.Select(Format)),-1);
                Gtk.gtk_entry_set_placeholder_text(entry,store==chat ? "输入陪聊记录…" : "记录工作想法…");
                Gtk.gtk_entry_set_text(entry,draft.Text);
                Gtk.gtk_label_set_text(status,store==chat ? "仅保存在本机，不会向 AI 发送" : "本地工作区 · 仅保存记录，不执行任务");
                UpdateDraft();
            }
            finally { refreshing=false; }
        }
        var callbacks=new List<Gtk.Signal>();
        void Bind(nint widget, string signal, Action action)
        {
            Gtk.Signal callback=(_,_) => { try { action(); } catch(Exception ex) { Gtk.gtk_label_set_text(status,ex.Message); } };
            callbacks.Add(callback);
            Gtk.g_signal_connect_data(widget,signal,callback,0,0,0);
        }
        Bind(window,"destroy",Gtk.gtk_main_quit);
        Bind(mode,"changed",()=> {
            if (refreshing) return;
            try
            {
                if (Marshal.PtrToStringUTF8(Gtk.gtk_combo_box_get_active_id(mode))=="work")
                {
                    string file = Path.Combine(Path.GetDirectoryName(path)!,"work-notes-v1.json");
                    if (new FileInfo(file).LinkTarget != null) throw new IOException("归档不能使用符号链接。");
                    store = work ??= new ConversationStore(file);
                }
                else store = chat;
                Refresh();
            }
            catch
            {
                refreshing = true;
                Gtk.gtk_combo_box_set_active_id(mode,store==chat ? "chat" : "work");
                refreshing = false;
                throw;
            }
        });
        Bind(select,"changed",()=> {
            if(!refreshing && Guid.TryParse(Marshal.PtrToStringUTF8(Gtk.gtk_combo_box_get_active_id(select)),out var id))
            { store.Select(id); Refresh(); }
        });
        Bind(settings,"clicked",()=>{ RefreshUsage(); Visible(panel,Gtk.gtk_widget_get_visible(panel)==0); });
        Bind(badge,"clicked",()=> {
            RefreshUsage();
            Gtk.gtk_widget_show_all(popover);
            Gtk.gtk_popover_popup(popover);
        });
        Bind(showDetails,"clicked",()=> {
            Gtk.gtk_popover_popdown(popover);
            Visible(panel,true);
            Gtk.gtk_entry_set_text(search,"用量");
        });
        Bind(search,"changed",()=> {
            bool any=false;
            foreach(var (widget,keywords) in options)
            {
                bool match = ComposerDraft.Matches(Text(search),keywords);
                Visible(widget,match); any |= match;
            }
            Visible(none,!any);
        });
        Bind(wrap,"toggled",()=>Gtk.gtk_text_view_set_wrap_mode(view,Checked(wrap) ? 3 : 0));
        Bind(names,"toggled",Refresh);
        Bind(entry,"changed",()=>{ if (!refreshing) UpdateDraft(); });
        Bind(attach,"clicked",()=>{ChooseFile(window,draft); UpdateDraft();});
        Bind(remove,"clicked",()=>{draft.Remove(draft.Files.Last().Id); UpdateDraft();});
        Bind(context,"clicked",()=> {
            Gtk.gtk_label_set_text(preview,draft.Preview(store.Selected,true));
            Visible(preview,Gtk.gtk_widget_get_visible(preview)==0);
        });
        void Save() {
            if(!draft.CanSubmit) return;
            var selected = store.Selected;
            store.UpdateMessages(selected.Id,selected.Messages.Append(draft.Message()).ToArray());
            drafts.Remove(selected.Id);
            Refresh();
            Gtk.gtk_label_set_text(status,"已保存到本机");
        }
        Bind(add,"clicked",Save); Bind(entry,"activate",()=>{if(Checked(enter)) Save();});
        Bind(create,"clicked",()=>{store.Create(); Refresh();});
        Gtk.gtk_widget_show_all(window);
        Visible(panel,false); Visible(none,false);
        Refresh();

        int result=0;
        Gtk.Idle? test=null;
        if(smoke)
        {
            test=_=>{
                try {
                    Gtk.gtk_button_clicked(badge);
                    Gtk.gtk_button_clicked(showDetails);
                    if (Gtk.gtk_widget_get_visible(panel)==0 || Gtk.gtk_widget_get_visible(usageText)==0 ||
                        Gtk.gtk_widget_get_visible(enter)!=0) throw new Exception("usage details");
                    Gtk.gtk_entry_set_text(search,"Enter");
                    if (Gtk.gtk_widget_get_visible(wrap)!=0 || Gtk.gtk_widget_get_visible(enter)==0) throw new Exception("settings filter");
                    Gtk.gtk_entry_set_text(entry,"GTK 合成测试");
                    Gtk.gtk_combo_box_set_active_id(mode,"work");
                    if (Text(entry)!="" || store==chat) throw new Exception("work isolation");
                    Gtk.gtk_combo_box_set_active_id(mode,"chat");
                    Gtk.gtk_button_clicked(context);
                    if (Gtk.gtk_widget_get_visible(preview)==0) throw new Exception("context preview");
                    Gtk.gtk_button_clicked(add);
                    var first=store.Selected.Id; Gtk.gtk_button_clicked(create);
                    if(store.Selected.Id==first || Gtk.gtk_combo_box_set_active_id(select,first.ToString())==0 ||
                       new ConversationStore(path).Selected.Messages.Single().Content!="GTK 合成测试") result=1;
                    else Console.WriteLine("PASS GTK search/drafts/context/edit/save/new/switch/reopen");
                }
                catch(Exception ex) {Console.Error.WriteLine(ex.Message);result=1;}
                finally {Gtk.gtk_widget_destroy(window);}
                return 0;
            };
            Gtk.g_idle_add(test,0);
        }
        Gtk.gtk_main(); GC.KeepAlive(callbacks); GC.KeepAlive(test); return result;
    }
}
