-- =====================================================================
-- 完工入库 业务端 vs 财务端 逐期核对（只读，用户 2026-11-24）：生产订单 ↔ PP05 生产收货结转，委外订单 ↔ WW03 委外入库结转。
-- 改 U 里 MTC_CA_F_RPT_RUN 的起止账期后整段执行。每个账期 × 凭证代码 × 项目一行；历史期和新框架账期都可以查。
--
-- 业务端 = 成本报表所取的运行（MTC_CA_F_RPT_RUN：承接账期及以前取历史回填 H，以后取凭单所用 / 最近一次成功正式运行）的 R_ORDER，
--          口径同 R02：完工数量或完工成本不为 0 的订单；订单类型在 WW_WORTYPES（默认 50）的算委外，10–40 算生产。
-- 财务端 = 已过账：OJDT.TransCode = PP05 / WW03、RefDate 在账期内（含冲销和重做）；
--          底稿：同一运行的 MTC_CA_R_JDT（历史期 = 旧 0801，新框架 = P70 生成的）。
-- 对应关系：
--   PP05 合计   = 借 存货（非 5001 科目）          ↔ 生产订单 完工成本·合计
--   PP05 材料   = 贷 500101                         ↔ 本级分摊·材料 + 本级分摊·委外（PP05 没有委外科目）
--   PP05 人工   = 贷 500102                         ↔ 本级分摊·人工
--   PP05 制造   = 贷 500103                         ↔ 本级分摊·制造
--   WW03 合计   = 借 存货（非 1408 科目）           ↔ 委外订单 完工成本·合计
--   WW03 材料   = 贷 140801                         ↔ 完工成本·合计 − 本级委外（领料带入的材料和半成品全额）
--   WW03 加工费 = 贷 140802                         ↔ 本级分摊·委外（订单 '#SUBFEE' 结转）
-- 注意：旧框架（历史期）WW03 的 140802 取的是当月总账 140802 发生额、140801 倒挤，不按订单加工费，所以历史期 WW03 材料 / 加工费可能互相有差、合计一致；
--       新框架按订单加工费结转（S4）。历史期回填时已按 PP05 / WW03 对齐（22_legacy_load.sql，L09 / L10）。
-- 业务端按订单逐单舍入到分再合计（= R02 明细各行之和，用户 2026-11-24）。只返回汇总金额，不含单据明细。
-- =====================================================================
WITH U AS (SELECT X."FcCode", X."RunId", X."D0", X."D1", X."RunSrc",
                  IFNULL("MTC_CA_F_PARAM"('WW_WORTYPES', X."FcCode"), ',50,') AS "WwT"
             FROM "MTC_CA_F_RPT_RUN"('2024-12', '2026-10') X),   -- ← 起止账期改这里
     -- 财务·已过账
     PJ AS (SELECT U."FcCode", J."TransCode" AS "TC", COUNT(DISTINCT J."TransId") AS "Cnt",
                   SUM(CASE WHEN J."TransCode" = 'PP05' AND L."Account" NOT LIKE '5001%' THEN IFNULL(L."Debit", 0) - IFNULL(L."Credit", 0)
                            WHEN J."TransCode" = 'WW03' AND L."Account" NOT LIKE '1408%' THEN IFNULL(L."Debit", 0) - IFNULL(L."Credit", 0) ELSE 0 END) AS "Dr",
                   SUM(CASE WHEN L."Account" IN ('500101', '140801') THEN IFNULL(L."Credit", 0) - IFNULL(L."Debit", 0) ELSE 0 END) AS "Mat",
                   SUM(CASE WHEN L."Account" = '500102' THEN IFNULL(L."Credit", 0) - IFNULL(L."Debit", 0) ELSE 0 END) AS "Lab",
                   SUM(CASE WHEN L."Account" = '500103' THEN IFNULL(L."Credit", 0) - IFNULL(L."Debit", 0) ELSE 0 END) AS "Mfg",
                   SUM(CASE WHEN L."Account" = '140802' THEN IFNULL(L."Credit", 0) - IFNULL(L."Debit", 0) ELSE 0 END) AS "Fee"
              FROM U
              JOIN "OJDT" J ON J."TransCode" IN ('PP05', 'WW03') AND J."RefDate" >= U."D0" AND J."RefDate" < ADD_DAYS(U."D1", 1)
              JOIN "JDT1" L ON L."TransId" = J."TransId"
             GROUP BY U."FcCode", J."TransCode"),
     -- 财务·底稿（报表所取运行的 R_JDT）
     DJ AS (SELECT U."FcCode", D."TransCode" AS "TC",
                   SUM(CASE WHEN D."TransCode" = 'PP05' AND D."AcctCode" NOT LIKE '5001%' THEN D."Debit" - D."Credit"
                            WHEN D."TransCode" = 'WW03' AND D."AcctCode" NOT LIKE '1408%' THEN D."Debit" - D."Credit" ELSE 0 END) AS "Dr",
                   SUM(CASE WHEN D."AcctCode" IN ('500101', '140801') THEN D."Credit" - D."Debit" ELSE 0 END) AS "Mat",
                   SUM(CASE WHEN D."AcctCode" = '500102' THEN D."Credit" - D."Debit" ELSE 0 END) AS "Lab",
                   SUM(CASE WHEN D."AcctCode" = '500103' THEN D."Credit" - D."Debit" ELSE 0 END) AS "Mfg",
                   SUM(CASE WHEN D."AcctCode" = '140802' THEN D."Credit" - D."Debit" ELSE 0 END) AS "Fee"
              FROM U JOIN "MTC_CA_R_JDT" D ON D."RunId" = U."RunId" AND D."TransCode" IN ('PP05', 'WW03')
             GROUP BY U."FcCode", D."TransCode"),
     -- 业务端（R02 口径）
     OB AS (SELECT U."FcCode",
                   CASE WHEN LOCATE(U."WwT", ',' || IFNULL(O."WorType", '') || ',') > 0 THEN 'WW03'
                        WHEN O."WorType" IN ('10', '20', '30', '40') THEN 'PP05' END AS "TC",
                   O."RecvQty", ROUND(O."CostAmt", 2) AS "CostAmt", ROUND(O."AllocLab", 2) AS "AllocLab", ROUND(O."AllocMfg", 2) AS "AllocMfg",
                   ROUND(IFNULL(S."CarSub", 0), 2) AS "Sub"   -- 逐单舍入到分，同 R02 各行之和
              FROM U
              JOIN "MTC_CA_R_ORDER" O ON O."RunId" = U."RunId"
              LEFT JOIN (SELECT "RunId", "OrderType", "OrderEntry", SUM("CarSub") AS "CarSub" FROM "MTC_CA_R_ORDER_MAT"
                          WHERE "ItemCode" IN ('#SUBFEE', '#WW03ADJ') GROUP BY "RunId", "OrderType", "OrderEntry") S
                     ON S."RunId" = O."RunId" AND S."OrderType" = O."OrderType" AND S."OrderEntry" = O."OrderEntry"
             WHERE O."RecvQty" <> 0 OR O."CostAmt" <> 0),
     BZ AS (SELECT "FcCode", "TC", COUNT(*) AS "Cnt",
                   SUM("CostAmt") AS "A", SUM("AllocLab") AS "Lab", SUM("AllocMfg") AS "Mfg", SUM("Sub") AS "Sub",
                   SUM(CASE WHEN "RecvQty" = 0 THEN "CostAmt" ELSE 0 END) AS "A0"
              FROM OB WHERE "TC" IS NOT NULL GROUP BY "FcCode", "TC"),
     K AS (SELECT U."FcCode", U."RunId", U."RunSrc", T."TC" FROM U, (SELECT 'PP05' AS "TC" FROM DUMMY UNION ALL SELECT 'WW03' FROM DUMMY) T),
     X AS (SELECT K."FcCode", K."RunId", K."RunSrc", K."TC", 1 AS "Seq", '合计（借 存货 / 完工成本·合计）' AS "Item",
                  PJ."Dr" AS "Post", DJ."Dr" AS "Draft", B."A" AS "Biz", B."A0" AS "Biz0", PJ."Cnt" AS "JCnt", B."Cnt" AS "OCnt"
             FROM K LEFT JOIN PJ ON PJ."FcCode" = K."FcCode" AND PJ."TC" = K."TC" LEFT JOIN DJ ON DJ."FcCode" = K."FcCode" AND DJ."TC" = K."TC"
             LEFT JOIN BZ B ON B."FcCode" = K."FcCode" AND B."TC" = K."TC"
           UNION ALL
           SELECT K."FcCode", K."RunId", K."RunSrc", K."TC", 2,
                  CASE WHEN K."TC" = 'PP05' THEN '材料（贷 500101 / 本级材料 + 本级委外）' ELSE '材料（贷 140801 / 合计 − 本级委外）' END,
                  PJ."Mat", DJ."Mat", CASE WHEN K."TC" = 'PP05' THEN B."A" - B."Lab" - B."Mfg" ELSE B."A" - B."Sub" END, NULL, NULL, NULL
             FROM K LEFT JOIN PJ ON PJ."FcCode" = K."FcCode" AND PJ."TC" = K."TC" LEFT JOIN DJ ON DJ."FcCode" = K."FcCode" AND DJ."TC" = K."TC"
             LEFT JOIN BZ B ON B."FcCode" = K."FcCode" AND B."TC" = K."TC"
           UNION ALL
           SELECT K."FcCode", K."RunId", K."RunSrc", K."TC", 3, '人工（贷 500102 / 本级分摊·人工）', PJ."Lab", DJ."Lab", B."Lab", NULL, NULL, NULL
             FROM K LEFT JOIN PJ ON PJ."FcCode" = K."FcCode" AND PJ."TC" = K."TC" LEFT JOIN DJ ON DJ."FcCode" = K."FcCode" AND DJ."TC" = K."TC"
             LEFT JOIN BZ B ON B."FcCode" = K."FcCode" AND B."TC" = K."TC"
            WHERE K."TC" = 'PP05'
           UNION ALL
           SELECT K."FcCode", K."RunId", K."RunSrc", K."TC", 4, '制造（贷 500103 / 本级分摊·制造）', PJ."Mfg", DJ."Mfg", B."Mfg", NULL, NULL, NULL
             FROM K LEFT JOIN PJ ON PJ."FcCode" = K."FcCode" AND PJ."TC" = K."TC" LEFT JOIN DJ ON DJ."FcCode" = K."FcCode" AND DJ."TC" = K."TC"
             LEFT JOIN BZ B ON B."FcCode" = K."FcCode" AND B."TC" = K."TC"
            WHERE K."TC" = 'PP05'
           UNION ALL
           SELECT K."FcCode", K."RunId", K."RunSrc", K."TC", 3, '加工费（贷 140802 / 本级分摊·委外）', PJ."Fee", DJ."Fee", B."Sub", NULL, NULL, NULL
             FROM K LEFT JOIN PJ ON PJ."FcCode" = K."FcCode" AND PJ."TC" = K."TC" LEFT JOIN DJ ON DJ."FcCode" = K."FcCode" AND DJ."TC" = K."TC"
             LEFT JOIN BZ B ON B."FcCode" = K."FcCode" AND B."TC" = K."TC"
            WHERE K."TC" = 'WW03')
SELECT "FcCode" AS "账期", IFNULL("RunSrc", '没有运行') AS "业务端取数", "RunId" AS "运行号", "TC" AS "凭证代码", "Item" AS "项目",
       ROUND("Post", 2) AS "财务·已过账", ROUND("Draft", 2) AS "财务·底稿", ROUND("Biz", 2) AS "业务端",
       ROUND(IFNULL("Post", 0) - IFNULL("Biz", 0), 2) AS "差额（已过账 − 业务）",
       ROUND(IFNULL("Draft", 0) - IFNULL("Biz", 0), 2) AS "差额（底稿 − 业务）",
       ROUND("Biz0", 2) AS "其中业务本期无完工订单",
       "JCnt" AS "已过账凭证张数", "OCnt" AS "业务订单数"
  FROM X
 ORDER BY "FcCode", "TC", "Seq";
