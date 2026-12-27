using System.Runtime.InteropServices;
using VirtualChat.Core;

namespace VirtualChat.Linux;

// Build-time dependencies: only .NET. Runtime: GTK 3, GLib, native graphical session.
internal static class Desktop
{
    internal static bool Init()
    {
        if (Gtk.gtk_init_check(0,0) != 0) return true;
        Console.Error.WriteLine("GTK could not open a display. Use a Wayland/X11 session or --smoke."); return false;
    }

    internal static int Run(ConversationStore store, string path, bool smoke, bool initialized=false)
    {
        if (!initialized && !Init()) return 2;
        var window = Gtk.gtk_window_new(0);
        Gtk.gtk_window_set_title(window,"VirtualChat · Linux");
        Gtk.gtk_window_set_default_size(window,680,480);
        var column = Gtk.gtk_box_new(1,8);
        Gtk.gtk_container_set_border_width(column,16);
        Gtk.gtk_container_add(window,column);
        void Pack(nint w,bool grow=false) => Gtk.gtk_box_pack_start(column,w,grow?1:0,grow?1:0,0);
        Pack(Gtk.gtk_label_new("会话记录  ·  本地预览，不会向 AI 发送"));
        var select = Gtk.gtk_combo_box_text_new(); Pack(select);
        var scroll = Gtk.gtk_scrolled_window_new(0,0); Pack(scroll,true);
        var view = Gtk.gtk_text_view_new(); Gtk.gtk_text_view_set_editable(view,0); Gtk.gtk_text_view_set_wrap_mode(view,3);
        Gtk.gtk_container_add(scroll,view);
        var entry = Gtk.gtk_entry_new(); Gtk.gtk_entry_set_placeholder_text(entry,"输入本地记录"); Pack(entry);
        var row = Gtk.gtk_box_new(0,8); Pack(row);
        var add = Gtk.gtk_button_new_with_label("保存到本机会话");
        var create = Gtk.gtk_button_new_with_label("新建会话");
        Gtk.gtk_box_pack_start(row,add,1,1,0); Gtk.gtk_box_pack_start(row,create,0,0,0);
        var status = Gtk.gtk_label_new(""); Pack(status);

        bool refreshing=false;
        void Refresh()
        {
            refreshing=true;
            try
            {
                Gtk.gtk_combo_box_text_remove_all(select);
                foreach(var c in store.Conversations) Gtk.gtk_combo_box_text_append(select,c.Id.ToString(),c.Title);
                Gtk.gtk_combo_box_set_active_id(select,store.Selected.Id.ToString());
                Gtk.gtk_text_buffer_set_text(Gtk.gtk_text_view_get_buffer(view),
                    string.Join("\n\n",store.Selected.Messages.Select(m=>(m.Role=="user"?"你":"AI")+"："+m.Content)), -1);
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
        Bind(select,"changed",()=> {
            if(!refreshing && Guid.TryParse(Marshal.PtrToStringUTF8(Gtk.gtk_combo_box_get_active_id(select)),out var id))
            { store.Select(id); Refresh(); }
        });
        void Save() {
            var text=Marshal.PtrToStringUTF8(Gtk.gtk_entry_get_text(entry))??"";
            if(string.IsNullOrWhiteSpace(text)) return;
            Program.AddLocal(store,text); Refresh(); Gtk.gtk_entry_set_text(entry,""); Gtk.gtk_label_set_text(status,"已保存到本机");
        }
        Bind(add,"clicked",Save); Bind(entry,"activate",Save);
        Bind(create,"clicked",()=>{store.Create(); Refresh();});
        Refresh(); Gtk.gtk_widget_show_all(window);

        int result=0;
        Gtk.Idle? test=null;
        if(smoke)
        {
            test=_=>{
                try {
                    Gtk.gtk_entry_set_text(entry,"GTK 合成测试"); Gtk.gtk_button_clicked(add);
                    var first=store.Selected.Id; Gtk.gtk_button_clicked(create);
                    if(store.Selected.Id==first || Gtk.gtk_combo_box_set_active_id(select,first.ToString())==0 ||
                       new ConversationStore(path).Selected.Messages.Single().Content!="GTK 合成测试") result=1;
                    else Console.WriteLine("PASS GTK edit/save/new/switch/reopen");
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
