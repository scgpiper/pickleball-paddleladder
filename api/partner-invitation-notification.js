import { timingSafeEqual } from "node:crypto";
import nodemailer from "nodemailer";
import { createClient } from "@supabase/supabase-js";

const UUID=/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
function equalSecret(value, expected){
  if(!value || !expected)return false;
  const a=Buffer.from(value),b=Buffer.from(expected);
  return a.length===b.length && timingSafeEqual(a,b);
}
function result(status,body){return Response.json(body,{status,headers:{"Cache-Control":"no-store"}});}
export function makeHandler({dbFactory=createClient,mailerFactory=nodemailer.createTransport}={}){
  return async function handle(request){
    if(request.method!=="POST")return result(405,{error:"Method not allowed"});
    if(!equalSecret(request.headers.get("x-partner-invite-webhook-secret"),
      process.env.PARTNER_INVITE_WEBHOOK_SECRET))return result(401,{error:"Unauthorized"});
    const required=["SUPABASE_URL","SUPABASE_SERVICE_ROLE_KEY",
      "SMTP_HOST","SMTP_PORT","SMTP_USER","SMTP_PASSWORD","SMTP_FROM","PADDLELADDER_BASE_URL"];
    if(required.some(key=>!process.env[key]))return result(503,{error:"Missing notification configuration"});
    let payload;
    try{payload=await request.json();}catch{return result(400,{error:"Invalid JSON"});}
    if(payload?.type!=="INSERT" || payload?.schema!=="public" ||
       payload?.table!=="pilot_partner_invitation_events" || !UUID.test(payload?.record?.id||""))
      return result(400,{error:"Invalid event"});
    const db=dbFactory(process.env.SUPABASE_URL,process.env.SUPABASE_SERVICE_ROLE_KEY,{
      auth:{persistSession:false,autoRefreshToken:false}
    });
    const {data,error}=await db.rpc("pilot_partner_invitation_notification_secure",{
      requested_event_id:payload.record.id
    });
    if(error)return result(500,{error:"Could not load invitation"});
    if(!Array.isArray(data) || data.length!==1)
      return result(200,{skipped:"No pending invitation"});
    const invite=data[0];
    const email=String(invite.partner_email||"").trim().toLowerCase();
    if(!UUID.test(invite.request_id||"") ||
       !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) ||
       !["mens","womens","mixed"].includes(invite.ladder) ||
       !invite.team_name || !invite.captain_name)
      return result(500,{error:"Invalid invitation details"});
    const port=Number(process.env.SMTP_PORT);
    if(!Number.isInteger(port) || port<1 || port>65535)
      return result(503,{error:"Invalid SMTP port"});
    const baseUrl=process.env.PADDLELADDER_BASE_URL;
    let page;
    try{
      page=new URL(baseUrl);
      if(page.protocol!=="https:")throw Error("Not HTTPS");
    }catch{return result(503,{error:"Invalid app base URL"});}
    const {error:claimError}=await db.from("pilot_partner_invitation_email_notices")
      .insert({request_id:invite.request_id,email});
    if(claimError?.code==="23505")return result(200,{sent:0,duplicate:1,failed:0});
    if(claimError)return result(503,{error:"Could not reserve notification"});
    const ladderLabel={mens:"Men's",womens:"Women's",mixed:"Mixed"}[invite.ladder];
    const subject="PaddleLadder: You're invited to join a team";
    const body=[
      "You've been invited to join a PaddleLadder team!",
      "",
      invite.captain_name+" has invited you to join "+invite.team_name+
        " in the "+ladderLabel+" Ladder.",
      "",
      "To respond, sign in with this email address (or create an account first),"+
        " complete your player profile, select the "+ladderLabel+
        " Ladder, and accept or decline the invitation.",
      "",
      "Open PaddleLadder: "+page.toString(),
      "",
      "If you weren't expecting this invitation, you can ignore this email.",
      "This email does not confirm team registration. Your team appears after you accept."
    ].join("\n");
    const mailer=mailerFactory({
      host:process.env.SMTP_HOST,port,secure:port===465,requireTLS:port!==465,
      auth:{user:process.env.SMTP_USER,pass:process.env.SMTP_PASSWORD},
      connectionTimeout:10000,greetingTimeout:10000,socketTimeout:15000
    });
    try{
      await mailer.sendMail({from:process.env.SMTP_FROM,to:email,subject,text:body});
      return result(200,{sent:1,duplicate:0,failed:0});
    }catch(e){
      console.error("Partner invitation notification failed",e);
      await db.from("pilot_partner_invitation_email_notices")
        .delete().eq("request_id",invite.request_id).eq("email",email);
      return result(503,{sent:0,duplicate:0,failed:1});
    }
  };
}
export function makeVercelHandler(options){
  const handle=makeHandler(options);
  return async function(req,res){
    const body=typeof req.body==="string"||Buffer.isBuffer(req.body)?req.body:
      JSON.stringify(req.body??{});
    const response=await handle(new Request("https://paddleladder.invalid/api/partner-invitation-notification",{
      method:req.method,
      headers:{"content-type":"application/json",
        "x-partner-invite-webhook-secret":req.headers?.["x-partner-invite-webhook-secret"]||""},
      body:req.method==="POST"?body:undefined
    }));
    res.setHeader("Cache-Control","no-store");
    res.status(response.status).json(await response.json());
  };
}
export default makeVercelHandler();
