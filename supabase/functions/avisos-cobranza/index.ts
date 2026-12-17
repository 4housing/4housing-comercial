// =====================================================================
// 4housing — Edge Function: avisos-cobranza
// Envía los avisos del circuito de cobro que la base deja en public.cobro_avisos:
//   venta_ganada · certificado · cobro_proximo · plan_renegociado · factura_vencida
// por mail (Microsoft Graph, app-only) y Teams (Workflow firmado), a los
// destinatarios de public.cobro_avisos_config. La llama pg_cron cada 5 minutos
// (job cobro-avisos-envio) con el header x-avisos-token, que se valida contra el
// vault de la base (no hay token en el código ni en los secrets).
// Cada aviso queda marcado con enviado_en, o con intentos + error (hasta 5).
// Secrets que reusa (los mismos de notificar-cobranza): GRAPH_TENANT_ID,
// GRAPH_CLIENT_ID, GRAPH_CLIENT_SECRET, GRAPH_SENDER.
// Ver sql/2026-12-17-cobro-facturacion-avisos.sql.
// =====================================================================
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const G = { tenant: Deno.env.get("GRAPH_TENANT_ID"), id: Deno.env.get("GRAPH_CLIENT_ID"), secret: Deno.env.get("GRAPH_CLIENT_SECRET"), sender: Deno.env.get("GRAPH_SENDER") };

const esc = (v: unknown) => String(v ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]!));
const sym = (m: string) => (m === "ARS" ? "$" : "USD");
const money = (v: unknown, m: string) => `${sym(m)} ${Number(v || 0).toLocaleString("es-AR", { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
const dmy = (v: unknown) => { const s = String(v || "").slice(0, 10); const p = s.split("-"); return p.length === 3 ? `${p[2]}/${p[1]}/${p[0]}` : s; };
const TIPO: Record<string, string> = { anticipo: "Anticipo", certificacion: "Certificación", hito: "Hito", movilizacion: "Movilización", saldo: "Saldo" };
const cond = (c: any) => (c?.condicion === "contado" ? "contado" : `a ${c?.dias} días de factura`);
const cobroTxt = (c: any) => {   // "Movilización · subhito 3", sin repetir el tipo si la descripción ya lo trae
  const t = TIPO[c?.tipo] || c?.tipo || "", d = String(c?.descripcion || "");
  return d ? (d.toLowerCase().startsWith(t.toLowerCase()) ? d : `${t} · ${d}`) : t;
};

type Msg = { asunto: string; titulo: string; facts: [string, string][]; lineas: string[]; link: string };

function armar(a: any, cfg: Record<string, string>): Msg {
  const d = a.datos || {}, mon = d.moneda || d.cobro?.moneda || "USD";
  const num = a.numero ? ` · ${a.numero}` : "";
  const base: [string, string][] = [["OE", a.ref || "—"], ["Cliente", d.cliente || "—"]];
  if (d.proyecto) base.push(["Proyecto", d.proyecto]);
  if (d.comercial) base.push(["Comercial", d.comercial]);
  const link = cfg.app_admin_url || "";
  if (a.tipo === "venta_ganada") {
    const fp = Array.isArray(d.forma_pago) ? d.forma_pago : [];
    return { asunto: `Nueva venta para cobrar${num} — ${a.ref || ""} — ${d.cliente || ""}`, titulo: "💰 Nueva venta para cobrar",
      facts: [...base, ["Monto", money(d.monto, d.moneda)], ["Unidad", d.unidad || "—"], ...(d.nota ? [["Nota", d.nota] as [string, string]] : [])],
      lineas: fp.map((l: any) => `${l.concepto || "—"}${l.monto != null ? " = " + money(l.monto, d.moneda) : ""}`), link };
  }
  if (a.tipo === "certificado") {
    const c = d.cobro || {};
    const comp = c.bruto != null ? [`Bruto ${money(c.bruto, mon)} (directo ${money(c.bruto_directo, mon)} + indirecto ${money(c.bruto_indirecto, mon)}) − anticipo ${money(c.descuento_anticipo, mon)}`] : [];
    return { asunto: `Cobro certificado — a facturar${num} — ${cobroTxt(c)} — ${money(c.monto, mon)}`, titulo: "📋 Cobro certificado — hay que facturar",
      facts: [...base, ["Cobro", cobroTxt(c)], ["A facturar", money(c.monto, mon)], ["Condición", cond(c)], ["Factura", d.entidad || c.entidad_id || "—"],
        ...(c.tc_criterio ? [["TC", c.tc_criterio] as [string, string]] : []), ["Certificado", `${dmy(c.certificado_en)} · ${c.certificado_por || ""}`],
        ...(c.certificado_nota ? [["Nota", c.certificado_nota] as [string, string]] : [])], lineas: comp, link };
  }
  if (a.tipo === "cobro_proximo") {
    const c = d.cobro || {};
    return { asunto: `Cobro próximo${num} — ${dmy(d.fecha_estimada)} — ${cobroTxt(c)} — ${money(c.monto, mon)}`, titulo: "⏰ Cobro próximo",
      facts: [...base, ["Cobro", cobroTxt(c)], ["Fecha estimada", dmy(d.fecha_estimada)], ["Monto", money(c.monto, mon)],
        ["Estado", c.estado === "certificado" ? "Certificado — a facturar" : "Pendiente de certificar"], ["Condición", cond(c)], ["Factura", d.entidad || "—"]], lineas: [], link };
  }
  if (a.tipo === "factura_vencida") {
    const c = d.cobro || {};
    return { asunto: `Factura vencida${num} — ${c.factura_nro || ""} — ${d.dias_vencida} días — ${cobroTxt(c)}`, titulo: "🔴 Factura vencida sin cobrar",
      facts: [...base, ["Cobro", cobroTxt(c)], ["Factura", `${c.factura_nro || "—"} del ${dmy(c.factura_fecha)}`], ["Venció", `${dmy(d.vencimiento)} (hace ${d.dias_vencida} días)`],
        ["Monto (sin IVA)", money(c.monto, mon)], ["Cobrado (neto)", money(d.cobrado, mon)], ["Factura de", d.entidad || "—"]],
      lineas: ["Se repite cada 7 días mientras siga sin cobrarse."], link };
  }
  // plan_renegociado
  const antes: any[] = Array.isArray(d.antes) ? d.antes : [], desp: any[] = Array.isArray(d.despues) ? d.despues : [];
  const tot = (xs: any[]) => xs.reduce((s, x) => s + Number(x.monto || 0), 0);
  const lineas = desp.map((x) => {
    const v = antes.find((y) => y.id === x.id);
    const cambio = !v ? " (nuevo)" : (v.fecha_estimada !== x.fecha_estimada || Number(v.monto) !== Number(x.monto)) ? ` (antes ${dmy(v.fecha_estimada)} · ${money(v.monto, mon)})` : "";
    return `${cobroTxt(x)} — ${dmy(x.fecha_estimada)} · ${money(x.monto, mon)}${cambio}`;
  });
  antes.filter((v) => !desp.find((x) => x.id === v.id)).forEach((v) => lineas.push(`QUITADO: ${cobroTxt(v)} — ${dmy(v.fecha_estimada)} · ${money(v.monto, mon)}`));
  return { asunto: `Plan de cobro renegociado${num} — ${a.ref || ""}`, titulo: "🔁 Plan de cobro renegociado por Comercial",
    facts: [...base, ["Motivo", d.motivo || "—"], ["Cambió", d.usuario || "—"], ["Total antes / ahora", `${money(tot(antes), mon)} / ${money(tot(desp), mon)}`]], lineas, link };
}

let _tok: string | null = null;
async function graphToken(): Promise<string> {
  if (_tok) return _tok;
  const r = await fetch(`https://login.microsoftonline.com/${G.tenant}/oauth2/v2.0/token`, { method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ client_id: G.id!, client_secret: G.secret!, scope: "https://graph.microsoft.com/.default", grant_type: "client_credentials" }) });
  if (!r.ok) throw new Error("token Graph " + r.status + " " + (await r.text()).slice(0, 200));
  _tok = (await r.json()).access_token; return _tok!;
}
async function enviarMail(m: Msg, para: string[]) {
  const html = `<div style="font-family:Arial,sans-serif;color:#37432c"><h2 style="color:#5f7a4e;margin:0 0 10px">${esc(m.titulo)}</h2><table style="border-collapse:collapse">`
    + m.facts.map(([k, v]) => `<tr><td style="padding:3px 12px 3px 0;color:#9a9080;vertical-align:top">${esc(k)}</td><td style="padding:3px 0;font-weight:600">${esc(v)}</td></tr>`).join("")
    + `</table>` + (m.lineas.length ? `<ul style="margin:10px 0;padding-left:18px">${m.lineas.map((l) => `<li style="margin:2px 0">${esc(l)}</li>`).join("")}</ul>` : "")
    + (m.link ? `<p style="margin-top:14px"><a href="${esc(m.link)}" style="background:#5f7a4e;color:#fff;padding:8px 14px;border-radius:6px;text-decoration:none">Abrir Cobranzas</a></p>` : "")
    + `<p style="margin-top:14px;color:#9a9080;font-size:12px">Aviso automático del circuito de cobro 4housing.</p></div>`;
  const r = await fetch(`https://graph.microsoft.com/v1.0/users/${encodeURIComponent(G.sender!)}/sendMail`, { method: "POST",
    headers: { Authorization: `Bearer ${await graphToken()}`, "Content-Type": "application/json" },
    body: JSON.stringify({ message: { subject: m.asunto, body: { contentType: "HTML", content: html }, toRecipients: para.map((x) => ({ emailAddress: { address: x } })) }, saveToSentItems: false }) });
  if (!r.ok) throw new Error("mail " + r.status + " " + (await r.text()).slice(0, 200));
}
async function enviarTeams(m: Msg, url: string) {
  const body = [{ type: "TextBlock", size: "Medium", weight: "Bolder", text: m.titulo, wrap: true },
    { type: "FactSet", facts: m.facts.map(([title, value]) => ({ title: title + ":", value })) },
    ...m.lineas.map((l) => ({ type: "TextBlock", text: "• " + l, wrap: true, spacing: "Small" }))];
  const card = { type: "message", attachments: [{ contentType: "application/vnd.microsoft.card.adaptive", content: { $schema: "http://adaptivecards.io/schemas/adaptive-card.json", type: "AdaptiveCard", version: "1.4", body,
    ...(m.link ? { actions: [{ type: "Action.OpenUrl", title: "Abrir Cobranzas", url: m.link }] } : {}) } }] };
  const r = await fetch(url, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(card) });
  if (!(r.ok || r.status === 202)) throw new Error("teams " + r.status);
}

Deno.serve(async (req) => {
  const tok = req.headers.get("x-avisos-token") || "";
  const { data: ok } = await sb.rpc("cobro_avisos_token_ok", { p: tok });
  if (ok !== true) return new Response("no autorizado", { status: 401 });

  const { data: cfgRows } = await sb.from("cobro_avisos_config").select("clave,valor");
  const cfg: Record<string, string> = Object.fromEntries((cfgRows || []).map((r: any) => [r.clave, r.valor]));
  const para = (cfg.destinatarios || "").split(",").map((x) => x.trim()).filter(Boolean);
  const hayMail = !!(G.tenant && G.id && G.secret && G.sender && para.length), hayTeams = !!cfg.teams_webhook;

  const { data: pend, error } = await sb.from("cobro_avisos").select("*").is("enviado_en", null).lt("intentos", 5).order("id").limit(25);
  if (error) return new Response(error.message, { status: 500 });
  const res: any[] = [];
  for (const a of pend || []) {
    const m = armar(a, cfg), errs: string[] = [];
    if (!hayMail && !hayTeams) errs.push("sin canales configurados (secrets de Graph / teams_webhook)");
    if (hayMail) { try { await enviarMail(m, para); } catch (e) { errs.push(String(e)); } }
    if (hayTeams) { try { await enviarTeams(m, cfg.teams_webhook); } catch (e) { errs.push(String(e)); } }
    // Enviado si salió por al menos un canal; el error del otro queda anotado.
    const salio = (hayMail || hayTeams) && errs.length < (Number(hayMail) + Number(hayTeams));
    await sb.from("cobro_avisos").update(salio ? { enviado_en: new Date().toISOString(), error: errs.join(" | ") || null, intentos: a.intentos + 1 }
                                              : { intentos: a.intentos + 1, error: errs.join(" | ") }).eq("id", a.id);
    res.push({ id: a.id, tipo: a.tipo, enviado: salio, error: errs.join(" | ") || null });
  }
  return new Response(JSON.stringify({ procesados: res.length, mail: hayMail, teams: hayTeams, res }), { headers: { "Content-Type": "application/json" } });
});
