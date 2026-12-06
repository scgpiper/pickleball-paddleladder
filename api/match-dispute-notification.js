import { timingSafeEqual } from "node:crypto";
import nodemailer from "nodemailer";
import { createClient } from "@supabase/supabase-js";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
function equalSecret(a,b) {
  if (!a || !b) return false;
  const x=Buffer.from(a), y=Buffer.from(b);
  return x.length===y.length && timingSafeEqual(x,y);
}
const reply=(status,body)=>Response.json(body,{status,headers:{"Cache-Control":"no-store"}});
export function makeHandler({dbFactory=createClient,mailerFactory=nodemailer.createTransport}={}) {
  return async function handle(request) {
    if(request.method!=="POST") return reply(405,{error:"Method not allowed"});
    if(!equalSecret(request.headers.get("x-dispute-webhook-secret"),process.env.DISPUTE_WEBHOOK_SECRET))
      return reply(401,{error:"Unauthorized"});
    const needed=["SUPABASE_URL","SUPABASE_SERVICE_ROLE_KEY","SMTP_HOST",
      "SMTP_PORT","SMTP_USER","SMTP_PASSWORD","SMTP_FROM","ADMIN_NOTIFICATION_EMAIL"];
    if(needed.some(k=>!process.env[k])) return reply(503,{error:"Missing notification settings"});
    let payload;
    try { payload=await request.json(); } catch { return reply(400,{error:"Invalid JSON"}); }
    if(payload?.type!=="INSERT" || payload?.schema!=="public" ||
      payload?.table!=="match_dispute_events" || !UUID.test(payload?.record?.id||""))
      return reply(400,{error:"Invalid event"});
    const db=dbFactory(process.env.SUPABASE_URL,process.env.SUPABASE_SERVICE_ROLE_KEY,{
      auth:{persistSession:false,autoRefreshToken:false}
    });
    const {data,error}=await db.rpc("match_dispute_notification_secure",{requested_event_id:payload.record.id});
    if(error){console.error("Dispute recipient lookup failed",error);return reply(500,{error:"Could not load notification"});}
    if(!Array.isArray(data)||!data.length) return reply(200,{skipped:"Event not found"});
    const e=data[0],kind=e.event_type;
    if(!["disputed","reopened","resubmitted"].includes(kind))
      return reply(400,{error:"Unrecognized event type"});
    const valid=email=>/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email);
    const addresses=(kind==="disputed" ? [process.env.ADMIN_NOTIFICATION_EMAIL] :
      data.map(r=>r.recipient_email)).map(x=>String(x||"").trim().toLowerCase()).filter(valid);
    const recipients=[...new Set(addresses)].slice(0,kind==="disputed"?1:4);
    if(!recipients.length) return reply(200,{skipped:"No recipients"});
    const port=Number(process.env.SMTP_PORT);
    if(!Number.isInteger(port)||port<1||port>65535) return reply(503,{error:"Invalid SMTP port"});
    const transport=mailerFactory({
      host:process.env.SMTP_HOST,port,secure:port===465,requireTLS:port!==465,
      auth:{user:process.env.SMTP_USER,pass:process.env.SMTP_PASSWORD},
      connectionTimeout:10000,greetingTimeout:10000,socketTimeout:15000
    });
    const match=e.challenger_name+" vs. "+e.challenged_name;
    const base=process.env.PADDLELADDER_BASE_URL || "https://vpaladder.pickleballpatrol.ca/";
    const subjects={
      disputed:"PaddleLadder ADMIN: result disputed — "+match,
      reopened:"PaddleLadder: score entry reopened — "+match,
      resubmitted:"PaddleLadder: corrected result awaiting confirmation — "+match
    };
    const explanations={
      disputed:"A player disputed the submitted result. Please sign in as administrator and open Admin Review. The standings have not been finalized.",
      reopened:"The administrator reopened score entry after a dispute. The teams may submit corrected scores.",
      resubmitted:"Corrected scores were submitted. Please sign in and confirm or dispute the result."
    };
    const message=[
      "Ladder: "+e.ladder,"Match: "+match,"",
      explanations[kind],"",
      ...(kind==="disputed" && e.scores ? ["Submitted scores (database format): "+e.scores,""] : []),
      "Open PaddleLadder: "+base
    ].join("\n");
    let sent=0,duplicate=0,failed=0;
    for(const email of recipients) {
      const {error:claim}=await db.from("match_dispute_email_notices")
        .insert({event_id:payload.record.id,email});
      if(claim?.code==="23505"){duplicate++;continue;}
      if(claim){console.error("Dispute email reservation failed",claim);failed++;continue;}
      try{
        await transport.sendMail({from:process.env.SMTP_FROM,to:email,subject:subjects[kind],text:message});
        const {error:mark}=await db.from("match_dispute_email_notices")
          .update({sent_at:new Date().toISOString()})
          .eq("event_id",payload.record.id).eq("email",email);
        if(mark) console.error("Dispute mail sent but timestamp update failed",mark);
        sent++;
      }catch(err){
        console.error("Dispute email send failed",err);
        const {error:release}=await db.from("match_dispute_email_notices")
          .delete().eq("event_id",payload.record.id).eq("email",email);
        if(release) console.error("Failed to release unsent dispute email",release);
        failed++;
      }
    }
    return reply(failed?503:200,{sent,duplicate,failed});
  };
}
export function makeVercelHandler(options) {
  const handler=makeHandler(options);
  return async function(req,res) {
    const body=typeof req.body==="string"||Buffer.isBuffer(req.body)?req.body:JSON.stringify(req.body??{});
    const result=await handler(new Request("https://pickleball-paddleladder.vercel.app/api/match-dispute-notification",{
      method:req.method,
      headers:{"content-type":"application/json",
        "x-dispute-webhook-secret":req.headers?.["x-dispute-webhook-secret"]||""},
      body:req.method==="POST"?body:undefined
    }));
    res.setHeader("Cache-Control","no-store");
    res.status(result.status).json(await result.json());
  };
}
export default makeVercelHandler();
