'use strict';
require.config({paths:{vs:'vs'}});
require(['vs/editor/editor.main'],function(){
 const bridge=window.webkit.messageHandlers.editorEvent;
 const ed=monaco.editor.create(document.getElementById('editor'),{automaticLayout:true,minimap:{enabled:false},links:false,wordWrap:'off',fontSize:13,contextmenu:false,readOnly:true,scrollBeyondLastLine:false,unicodeHighlight:{ambiguousCharacters:false}});
 let token='',setting=false;
 window.configureEditor=(text,lang,id,dark)=>{setting=true;token=id;ed.updateOptions({readOnly:!id});monaco.editor.setTheme(dark?'vs-dark':'vs');monaco.editor.setModelLanguage(ed.getModel(),lang);ed.setValue(text);setting=false;};
 window.setEditorTheme=dark=>monaco.editor.setTheme(dark?'vs-dark':'vs');
 ed.onDidChangeModelContent(()=>{if(!setting&&token)bridge.postMessage({id:token,value:ed.getValue()});});
 bridge.postMessage({ready:true});
},()=>window.webkit.messageHandlers.editorEvent.postMessage({failed:true}));
