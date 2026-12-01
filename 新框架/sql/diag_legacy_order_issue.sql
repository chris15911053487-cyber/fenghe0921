-- =====================================================================
-- 历史回填订单问题清单（只读，用户 2026-11-24 同意：先查清是哪几张订单，再改回填）
-- 对应 diag_recon_pp05_ww03.sql 的差额分类：
--   A 本期没有完工、却有完工成本的订单（PP05 2024-12 … 2025-04 每月约 101 万；WW03 2025-07 / 2025-10 / 2026-03）
--     推测：旧 0402 在“订单数量 − 本期入库 ≤ 0”时取订单全部实际领料（ActAmount），订单数量为 0 的订单每月都会算一次
--   B 有完工的订单，本级制造 / 人工 ≠ 订单自己在 0321_OWOR2 的分摊额（PP05 2025-05 / 06 / 07 制造多算）；“同号另一类订单”= #28
--   C 有完工的订单，完工成本 ≠ 本期生产 / 委外入库金额（PP05 2025-07 / 08 / 09 / 12、2026-01 等）
-- 起止账期改两处 MTC_CA_F_RPT_RUN 的参数。两段（分号分隔，可以分别选中执行）：第一段按 账期 × 类别 汇总（把这段结果告诉 AI 即可），
-- 第二段是订单明细（含订单号、产品、金额，是业务数据：只在本地看，告诉 AI 是什么情况，不用贴）。
-- 金额口径：业务 = 历史运行 R_ORDER（= 旧 0321_OWOR_SUM，已剔除 #28 无完工部分）；订单数量取旧 0321_OWOR_SUM.WorQty（计算时的值）和 B1 当前计划数量。
-- =====================================================================
WITH U AS (SELECT X."FcCode", X."RunId" FROM "MTC_CA_F_RPT_RUN"('2024-12', '2026-09') X WHERE X."RunId" IS NOT NULL),   -- ← 起止账期
     OS AS (SELECT "FcCode", IFNULL("DocType", '202') AS "OT", TO_INTEGER("WorEntry") AS "OE", MAX("WorQty") AS "WorQty"
              FROM "MTC_COST_0321_OWOR_SUM" WHERE TO_NVARCHAR("WorEntry") LIKE_REGEXPR '^[0-9]+$' AND "FcCode" IN (SELECT "FcCode" FROM U)
             GROUP BY "FcCode", IFNULL("DocType", '202'), TO_INTEGER("WorEntry")),
     W2 AS (SELECT "FcCode", IFNULL("DocType", '202') AS "OT", TO_INTEGER("WorEntry") AS "OE",
                   -SUM(CASE WHEN "CostCode" = '30' THEN IFNULL("Amount", 0) ELSE 0 END) AS "F",
                   -SUM(CASE WHEN "CostCode" = '40' THEN IFNULL("Amount", 0) ELSE 0 END) AS "L"
              FROM "MTC_COST_0321_OWOR2" WHERE TO_NVARCHAR("WorEntry") LIKE_REGEXPR '^[0-9]+$' AND "FcCode" IN (SELECT "FcCode" FROM U)
             GROUP BY "FcCode", IFNULL("DocType", '202'), TO_INTEGER("WorEntry")),
     RC AS (SELECT L."RunId", L."OrderType", L."OrderEntry", SUM(L."Amount") AS "Amt"
              FROM "MTC_CA_R_LINE" L WHERE L."RunId" IN (SELECT "RunId" FROM U)
               AND L."TransCode" IN ('I03', 'I07', 'I08', 'I09', 'I90') AND L."OrderEntry" IS NOT NULL
             GROUP BY L."RunId", L."OrderType", L."OrderEntry"),
     B AS (SELECT U."FcCode", O."OrderType", O."OrderEntry", S."OrderNum", O."WorType", O."ItemCode", O."RecvQty", O."CostAmt",
                  O."AllocMfg", O."AllocLab", S."PlannedQty", OS."WorQty", IFNULL(W2."F", 0) AS "OwnF", IFNULL(W2."L", 0) AS "OwnL", IFNULL(RC."Amt", 0) AS "Rcpt",
                  CASE WHEN EXISTS (SELECT 1 FROM W2 X WHERE X."FcCode" = U."FcCode" AND X."OE" = O."OrderEntry" AND X."OT" <> O."OrderType")
                       THEN 'Y' ELSE 'N' END AS "SameNo"
             FROM U
             JOIN "MTC_CA_R_ORDER" O ON O."RunId" = U."RunId"
             LEFT JOIN "MTC_CA_S_ORDER" S ON S."RunId" = O."RunId" AND S."OrderType" = O."OrderType" AND S."OrderEntry" = O."OrderEntry"
             LEFT JOIN OS ON OS."FcCode" = U."FcCode" AND OS."OT" = O."OrderType" AND OS."OE" = O."OrderEntry"
             LEFT JOIN W2 ON W2."FcCode" = U."FcCode" AND W2."OT" = O."OrderType" AND W2."OE" = O."OrderEntry"
             LEFT JOIN RC ON RC."RunId" = O."RunId" AND RC."OrderType" = O."OrderType" AND RC."OrderEntry" = O."OrderEntry"),
     I AS (SELECT B.*, 'A 无完工却有完工成本' AS "Cat", B."CostAmt" AS "Diff",
                  CASE WHEN IFNULL(B."WorQty", 0) <= 0 THEN '旧表订单数量 ≤ 0' ELSE '旧表订单数量 > 0' END AS "Note"
             FROM B WHERE B."RecvQty" = 0 AND ABS(B."CostAmt") >= 0.005
           UNION ALL
           SELECT B.*, 'B 本级制造 / 人工 ≠ 自己的分摊额', B."AllocMfg" + B."AllocLab" - B."OwnF" - B."OwnL",
                  CASE WHEN B."SameNo" = 'Y' THEN '有同号另一类订单（#28）' ELSE '没有同号订单' END
             FROM B WHERE B."RecvQty" <> 0 AND (ABS(B."AllocMfg" - B."OwnF") >= 0.01 OR ABS(B."AllocLab" - B."OwnL") >= 0.01)
           UNION ALL
           SELECT B.*, 'C 完工成本 ≠ 入库金额', B."CostAmt" - B."Rcpt",
                  CASE WHEN B."Rcpt" = 0 THEN '没有找到入库行' WHEN B."WorType" = '30' THEN '返工单' ELSE '' END
             FROM B WHERE B."RecvQty" <> 0 AND ABS(B."CostAmt" - B."Rcpt") >= 0.01)
SELECT "FcCode" AS "账期", "Cat" AS "类别", "Note" AS "说明",
       CASE WHEN "WorType" = '50' THEN '委外' WHEN "WorType" IN ('10', '20', '30', '40') THEN '生产' ELSE IFNULL("WorType", '?') END AS "订单类",
       COUNT(*) AS "订单数", ROUND(SUM("Diff"), 2) AS "差额合计（业务 − 对照）",
       ROUND(SUM(CASE WHEN "Cat" LIKE 'B%' THEN "AllocMfg" - "OwnF" END), 2) AS "其中制造", ROUND(SUM(CASE WHEN "Cat" LIKE 'B%' THEN "AllocLab" - "OwnL" END), 2) AS "其中人工"
  FROM I
 GROUP BY "FcCode", "Cat", "Note", CASE WHEN "WorType" = '50' THEN '委外' WHEN "WorType" IN ('10', '20', '30', '40') THEN '生产' ELSE IFNULL("WorType", '?') END
 ORDER BY 1, 2, 3;

-- 第二段：订单明细（业务数据，只在本地看）
WITH U AS (SELECT X."FcCode", X."RunId" FROM "MTC_CA_F_RPT_RUN"('2024-12', '2026-09') X WHERE X."RunId" IS NOT NULL),   -- ← 起止账期
     OS AS (SELECT "FcCode", IFNULL("DocType", '202') AS "OT", TO_INTEGER("WorEntry") AS "OE", MAX("WorQty") AS "WorQty"
              FROM "MTC_COST_0321_OWOR_SUM" WHERE TO_NVARCHAR("WorEntry") LIKE_REGEXPR '^[0-9]+$' AND "FcCode" IN (SELECT "FcCode" FROM U)
             GROUP BY "FcCode", IFNULL("DocType", '202'), TO_INTEGER("WorEntry")),
     W2 AS (SELECT "FcCode", IFNULL("DocType", '202') AS "OT", TO_INTEGER("WorEntry") AS "OE",
                   -SUM(CASE WHEN "CostCode" = '30' THEN IFNULL("Amount", 0) ELSE 0 END) AS "F",
                   -SUM(CASE WHEN "CostCode" = '40' THEN IFNULL("Amount", 0) ELSE 0 END) AS "L"
              FROM "MTC_COST_0321_OWOR2" WHERE TO_NVARCHAR("WorEntry") LIKE_REGEXPR '^[0-9]+$' AND "FcCode" IN (SELECT "FcCode" FROM U)
             GROUP BY "FcCode", IFNULL("DocType", '202'), TO_INTEGER("WorEntry")),
     RC AS (SELECT L."RunId", L."OrderType", L."OrderEntry", SUM(L."Amount") AS "Amt"
              FROM "MTC_CA_R_LINE" L WHERE L."RunId" IN (SELECT "RunId" FROM U)
               AND L."TransCode" IN ('I03', 'I07', 'I08', 'I09', 'I90') AND L."OrderEntry" IS NOT NULL
             GROUP BY L."RunId", L."OrderType", L."OrderEntry"),
     B AS (SELECT U."FcCode", O."OrderType", O."OrderEntry", S."OrderNum", O."WorType", O."ItemCode", O."RecvQty", O."CostAmt",
                  O."AllocMfg", O."AllocLab", S."PlannedQty", OS."WorQty", IFNULL(W2."F", 0) AS "OwnF", IFNULL(W2."L", 0) AS "OwnL", IFNULL(RC."Amt", 0) AS "Rcpt",
                  CASE WHEN EXISTS (SELECT 1 FROM W2 X WHERE X."FcCode" = U."FcCode" AND X."OE" = O."OrderEntry" AND X."OT" <> O."OrderType")
                       THEN 'Y' ELSE 'N' END AS "SameNo"
             FROM U
             JOIN "MTC_CA_R_ORDER" O ON O."RunId" = U."RunId"
             LEFT JOIN "MTC_CA_S_ORDER" S ON S."RunId" = O."RunId" AND S."OrderType" = O."OrderType" AND S."OrderEntry" = O."OrderEntry"
             LEFT JOIN OS ON OS."FcCode" = U."FcCode" AND OS."OT" = O."OrderType" AND OS."OE" = O."OrderEntry"
             LEFT JOIN W2 ON W2."FcCode" = U."FcCode" AND W2."OT" = O."OrderType" AND W2."OE" = O."OrderEntry"
             LEFT JOIN RC ON RC."RunId" = O."RunId" AND RC."OrderType" = O."OrderType" AND RC."OrderEntry" = O."OrderEntry")
SELECT "FcCode" AS "账期",
       CASE WHEN "RecvQty" = 0 AND ABS("CostAmt") >= 0.005 THEN 'A'
            WHEN ABS("AllocMfg" - "OwnF") >= 0.01 OR ABS("AllocLab" - "OwnL") >= 0.01 THEN 'B' ELSE 'C' END
       || CASE WHEN "RecvQty" <> 0 AND (ABS("AllocMfg" - "OwnF") >= 0.01 OR ABS("AllocLab" - "OwnL") >= 0.01) AND ABS("CostAmt" - "Rcpt") >= 0.01 THEN '+C' ELSE '' END AS "类别",
       "MTC_CA_F_RPT_OTNAME"("OrderType") AS "订单单据", "OrderNum" AS "订单号 Num", "OrderEntry" AS "订单 Entry",
       "MTC_CA_F_RPT_WTNAME"("WorType") AS "订单类型", "ItemCode" AS "产品",
       "WorQty" AS "旧表订单数量", "PlannedQty" AS "B1 计划数量", "RecvQty" AS "本期完工数量",
       ROUND("CostAmt", 2) AS "完工成本", ROUND("Rcpt", 2) AS "入库金额",
       ROUND("AllocMfg", 2) AS "本级制造", ROUND("OwnF", 2) AS "自己的分摊·制造", ROUND("AllocLab", 2) AS "本级人工", ROUND("OwnL", 2) AS "自己的分摊·人工",
       "SameNo" AS "有同号另一类订单"
  FROM B
 WHERE ("RecvQty" = 0 AND ABS("CostAmt") >= 0.005)
    OR ("RecvQty" <> 0 AND (ABS("AllocMfg" - "OwnF") >= 0.01 OR ABS("AllocLab" - "OwnL") >= 0.01 OR ABS("CostAmt" - "Rcpt") >= 0.01))
 ORDER BY "FcCode", 2, ABS("CostAmt") DESC;
