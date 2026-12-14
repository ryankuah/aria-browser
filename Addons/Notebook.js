// @ts-check
/// <reference path="../aria.d.ts" />
export default defineComponent({
  name: "Notebook", title: "Notes", icon: "note.text",
  summary: "An offline document. Open with ⌥⌘N or place a copy in a panel.",
  opensAs: "page", route: "notes", activate: [shortcut("cmd+opt+n")],
  services: { notebook: "^1" },
  application: {
    contract: "notebook",
    html: `<style>
    :root{color-scheme:light dark;font:14px -apple-system,sans-serif}
    body{display:flex;flex-direction:column;gap:12px;margin:0;padding:16px;box-sizing:border-box;height:100vh}
    header{display:flex;gap:8px;align-items:center;flex-wrap:wrap}
    b{margin-right:auto;font-size:18px}button{font:inherit;border-radius:7px;padding:5px 10px}
    textarea{flex:1;resize:none;outline:none;border:1px solid #8885;padding:12px;border-radius:9px;font:16px/1.6 -apple-system;background:#8881;color:inherit}
    output{font-size:12px;opacity:.75}
    </style><header><b>Notes</b><button id="reload">Reload</button><button id="save">Save</button></header>
    <textarea id="note" placeholder="Write a note or clip a page…" aria-label="Notes" disabled></textarea><output id="statusText" role="status"></output>
    <script>
    const book=aria.service(), note=document.querySelector("textarea"), statusLine=document.querySelector("output");
    let revision=-1, dirty=false;
    const status=text=>statusLine.textContent=text;
    async function refresh(){
      try{
        const data=await book.state();
        if(dirty){if(data.revision!==revision)status("Another view saved changes. Copy your draft before reloading.");return}
        if(data.revision<revision)return;
        revision=data.revision;note.value=data.text;note.disabled=false;status("Saved on this Mac")
      }catch{status("Notebook unavailable. Try Reload.")}
    }
    note.oninput=()=>{dirty=true;status("Unsaved")};
    document.querySelector("#reload").onclick=()=>{dirty=false;refresh()};
    document.querySelector("#save").onclick=async()=>{
      if(!dirty||revision<0)return;
      const text=note.value;
      try{
        const data=await book.save({revision,text});revision=data.revision;dirty=note.value!==text;
        status(dirty?"Unsaved":"Saved on this Mac")
      }catch{status("Could not save. Copy your draft before reloading.")}
    };
    window.addEventListener("ariachange",refresh);refresh();
    </script>`,
  },
});
