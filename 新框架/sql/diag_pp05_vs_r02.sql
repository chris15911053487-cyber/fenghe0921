-- =====================================================================
-- 历史期 R02 与已过账 PP05 生产收货结转凭证逐期比对料工费（只读，用户 2026-11-24：R02 2026-09 与 PP05 对上，2026-08 及以前对不上，
-- 要求料工费一分钱不差）。改 P 里的起止账期后整段执行，每个账期 × 项目（合计 / 材料 / 人工 / 制造 / 委外）一行。
--
-- 旧 0801 的 PP05 不是按订单生成的：
--   借 存货（StockAct）= 0302 业务类型 B01、科目 500101 的生产入库金额；
--   贷 500102 / 500103 = 0311 本期归集的费用全额（按 CalAcctCode：500102 = 人工，其余 = 制造），不是分给订单的金额；
--   贷 500101 = 借方 − 0311 费用合计（倒挤，订单上的委外加工费也在这里面）。
-- R02（生产类 10–40）的完工成本取订单（0321_OWOR_SUM → 历史运行 R_ORDER），本级人工 / 制造 = 0312 分给订单的金额。
--
-- 各列（金额，差额 = 已过账 − R02）：
--   已过账 PP05：OJDT（TransCode PP05，RefDate 在账期内，含冲销和重做）；借方取存货科目（非 5001 开头），贷方取 500101 / 500102 / 500103
--   旧表 0801：MTC_COST_0801_TOOJDT 现在的 PP05（≠ 已过账 = 凭证过账后旧框架又重算过，或凭证在 B1 里手工改过）
--   0311 归集、0321_OWOR2 已分摊：只有人工、制造两行（归集 ≠ 已分摊 = 当期没分出去的费用，凭证里被材料吸收）
--   R02：报表所取的历史运行（成功的最大运行号）R_ORDER，订单类型 10–40，完工数量或完工成本不为 0；
--        合计 = 完工成本·合计，材料 / 人工 / 制造 / 委外 = 本级分摊四项（材料 = 合计 − 本级制造 − 人工 − 委外）
--   R02 中本期无完工订单：上面 R02 里完工数量为 0 的订单（这部分没有入库，不在 PP05 借方里）
-- =====================================================================
WITH P AS (SELECT '2026-07' AS "F0", '2026-08' AS "F1" FROM DUMMY),
     FC AS (SELECT O."Code" AS "FC", TO_DATE(O."F_RefDate") AS "D0", TO_DATE(O."T_RefDate") AS "D1"
              FROM "OFPR" O, P WHERE O."Code" BETWEEN P."F0" AND P."F1"),
     PJ AS (SELECT F."FC",
                   SUM(CASE WHEN L."Account" NOT LIKE '5001%' THEN IFNULL(L."Debit", 0) - IFNULL(L."Credit", 0) ELSE 0 END) AS "Dr",
                   SUM(CASE WHEN L."Account" = '500101' THEN IFNULL(L."Credit", 0) - IFNULL(L."Debit", 0) ELSE 0 END) AS "Mat",
                   SUM(CASE WHEN L."Account" = '500102' THEN IFNULL(L."Credit", 0) - IFNULL(L."Debit", 0) ELSE 0 END) AS "Lab",
                   SUM(CASE WHEN L."Account" = '500103' THEN IFNULL(L."Credit", 0) - IFNULL(L."Debit", 0) ELSE 0 END) AS "Mfg"
              FROM FC F
              JOIN "OJDT" J ON J."TransCode" = 'PP05' AND J."RefDate" >= F."D0" AND J."RefDate" < ADD_DAYS(F."D1", 1)
              JOIN "JDT1" L ON L."TransId" = J."TransId"
             GROUP BY F."FC"),
     OJ AS (SELECT T."FcCode" AS "FC",
                   SUM(CASE WHEN T."AcctCode" NOT LIKE '5001%' THEN IFNULL(T."Debit", 0) - IFNULL(T."Credit", 0) ELSE 0 END) AS "Dr",
                   SUM(CASE WHEN T."AcctCode" = '500101' THEN IFNULL(T."Credit", 0) - IFNULL(T."Debit", 0) ELSE 0 END) AS "Mat",
                   SUM(CASE WHEN T."AcctCode" = '500102' THEN IFNULL(T."Credit", 0) - IFNULL(T."Debit", 0) ELSE 0 END) AS "Lab",
                   SUM(CASE WHEN T."AcctCode" = '500103' THEN IFNULL(T."Credit", 0) - IFNULL(T."Debit", 0) ELSE 0 END) AS "Mfg"
              FROM "MTC_COST_0801_TOOJDT" T, P
             WHERE T."TransCode" = 'PP05' AND T."FcCode" BETWEEN P."F0" AND P."F1"
             GROUP BY T."FcCode"),
     EX AS (SELECT E."FcCode" AS "FC",
                   SUM(CASE WHEN E."CalAcctCode" = '500102' THEN IFNULL(E."Amount", 0) ELSE 0 END) AS "Lab",
                   SUM(CASE WHEN IFNULL(E."CalAcctCode", '') <> '500102' THEN IFNULL(E."Amount", 0) ELSE 0 END) AS "Mfg"
              FROM "MTC_COST_0311_PRODUCTEXP_ADD" E, P
             WHERE E."FcCode" BETWEEN P."F0" AND P."F1"
             GROUP BY E."FcCode"),
     AL AS (SELECT W."FcCode" AS "FC",   -- 0312 写的分摊额为负数
                   -SUM(CASE WHEN W."CostCode" = '40' THEN IFNULL(W."Amount", 0) ELSE 0 END) AS "Lab",
                   -SUM(CASE WHEN W."CostCode" = '30' THEN IFNULL(W."Amount", 0) ELSE 0 END) AS "Mfg"
              FROM "MTC_COST_0321_OWOR2" W, P
             WHERE W."FcCode" BETWEEN P."F0" AND P."F1"
             GROUP BY W."FcCode"),
     H AS (SELECT R."FcCode" AS "FC", MAX(R."RunId") AS "RunId" FROM "MTC_CA_RUN" R, P
            WHERE R."FcCode" BETWEEN P."F0" AND P."F1" AND R."RunType" = 'H' AND R."Scenario" = 'LEGACY' AND R."Status" = 'OK'
            GROUP BY R."FcCode"),
     R2 AS (SELECT H."FC",
                   SUM(ROUND(O."CostAmt", 2)) AS "A", SUM(ROUND(O."AllocLab", 2)) AS "Lab", SUM(ROUND(O."AllocMfg", 2)) AS "Mfg", SUM(ROUND(IFNULL(S."CarSub", 0), 2)) AS "Sub",   -- 逐单舍入，同 R02 各行之和
                   SUM(CASE WHEN O."RecvQty" = 0 THEN O."CostAmt" ELSE 0 END) AS "A0",
                   SUM(CASE WHEN O."RecvQty" = 0 THEN O."AllocLab" ELSE 0 END) AS "Lab0",
                   SUM(CASE WHEN O."RecvQty" = 0 THEN O."AllocMfg" ELSE 0 END) AS "Mfg0",
                   SUM(CASE WHEN O."RecvQty" = 0 THEN IFNULL(S."CarSub", 0) ELSE 0 END) AS "Sub0"
              FROM H
              JOIN "MTC_CA_R_ORDER" O ON O."RunId" = H."RunId"
              LEFT JOIN "MTC_CA_R_ORDER_MAT" S ON S."RunId" = O."RunId" AND S."OrderType" = O."OrderType" AND S."OrderEntry" = O."OrderEntry"
                                             AND S."ItemCode" = '#SUBFEE'
             WHERE O."WorType" IN ('10', '20', '30', '40') AND (O."RecvQty" <> 0 OR O."CostAmt" <> 0)
             GROUP BY H."FC"),
     X AS (SELECT F."FC", 1 AS "Seq", '合计（存货借方 / 完工成本·合计）' AS "Item",
                  PJ."Dr" AS "Post", OJ."Dr" AS "Old", CAST(NULL AS DECIMAL(19,6)) AS "Exp", CAST(NULL AS DECIMAL(19,6)) AS "Alc",
                  R2."A" AS "R", R2."A0" AS "R0"
             FROM FC F LEFT JOIN PJ ON PJ."FC" = F."FC" LEFT JOIN OJ ON OJ."FC" = F."FC" LEFT JOIN R2 ON R2."FC" = F."FC"
           UNION ALL
           SELECT F."FC", 2, '材料（贷 500101 / 本级分摊·材料）', PJ."Mat", OJ."Mat", NULL, NULL,
                  R2."A" - R2."Lab" - R2."Mfg" - R2."Sub", R2."A0" - R2."Lab0" - R2."Mfg0" - R2."Sub0"
             FROM FC F LEFT JOIN PJ ON PJ."FC" = F."FC" LEFT JOIN OJ ON OJ."FC" = F."FC" LEFT JOIN R2 ON R2."FC" = F."FC"
           UNION ALL
           SELECT F."FC", 3, '人工（贷 500102 / 本级分摊·人工）', PJ."Lab", OJ."Lab", EX."Lab", AL."Lab", R2."Lab", R2."Lab0"
             FROM FC F LEFT JOIN PJ ON PJ."FC" = F."FC" LEFT JOIN OJ ON OJ."FC" = F."FC" LEFT JOIN EX ON EX."FC" = F."FC"
             LEFT JOIN AL ON AL."FC" = F."FC" LEFT JOIN R2 ON R2."FC" = F."FC"
           UNION ALL
           SELECT F."FC", 4, '制造（贷 500103 / 本级分摊·制造）', PJ."Mfg", OJ."Mfg", EX."Mfg", AL."Mfg", R2."Mfg", R2."Mfg0"
             FROM FC F LEFT JOIN PJ ON PJ."FC" = F."FC" LEFT JOIN OJ ON OJ."FC" = F."FC" LEFT JOIN EX ON EX."FC" = F."FC"
             LEFT JOIN AL ON AL."FC" = F."FC" LEFT JOIN R2 ON R2."FC" = F."FC"
           UNION ALL
           SELECT F."FC", 5, '委外（PP05 没有单独科目，含在材料里 / 本级分摊·委外）', NULL, NULL, NULL, NULL, R2."Sub", R2."Sub0"
             FROM FC F LEFT JOIN R2 ON R2."FC" = F."FC")
SELECT "FC" AS "账期", "Item" AS "项目",
       ROUND("Post", 2) AS "已过账 PP05", ROUND("Old", 2) AS "旧表 0801 PP05",
       ROUND("Exp", 2) AS "0311 归集", ROUND("Alc", 2) AS "0321_OWOR2 已分摊",
       ROUND("R", 2) AS "R02（生产类 10–40）",
       CASE WHEN "Seq" < 5 THEN ROUND(IFNULL("Post", 0) - IFNULL("R", 0), 2) END AS "差额（已过账 − R02）",
       ROUND("R0", 2) AS "其中 R02 本期无完工订单"
  FROM X
 ORDER BY "FC", "Seq";
