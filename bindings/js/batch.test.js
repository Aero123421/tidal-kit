import {test} from "node:test";
import assert from "node:assert/strict";
import { Tidal } from "./index.js";
test("A batch commits atomically and matches the immediate API", async()=>{
 const a=await Tidal.create(60,8), b=await Tidal.create(60,8);
 try{
 a.batch([{op:"fill",x:0,y:0,width:60,height:8},{op:"text",x:3,y:2,value:"大阪 Zig"}, {op:"line",x:4,y:16,x1:100,y1:21,fg:0x88eeff},{op:"progress",x:5,y:6,width:40,value:0.5,bg:0x0a1122,fg:0xaceace}]);
 b.fill(0,0,60,8);
 b.text(3,2,"大阪 Zig");
 b.line(4,16,100,21,0x88eeff);
 b.progress(5,6,40,0.5,{bg:0x0a1122,fg:0xaceace});
 assert.deepEqual(a.render(),b.render());
 assert.throws(()=>a.batch([{op:"text",x:0,y:0,value:"discard"},{op:"bad"}]));
 assert.equal(a.render().length,0);
 }finally{a.destroy();b.destroy();}
});
