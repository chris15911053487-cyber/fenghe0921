-- =====================================================================
-- 历史回填订单完工成本 vs 旧 0321_OWOR_SUM 逐单比对（只读，用户 2026-11-23：2026-09 生产订单 10–40 合计差 18.80，差在制造）
-- 2026-11-24 改为一次比多个账期（用户：2026-09 对上了，2026-08 及以前对不上），每个账期 × 类别一行。
-- 改 P 里的起止账期后整段执行（只看一期就起止相同）。只返回分类汇总（订单数、差额合计），不含单据明细；把有行的账期和类别告诉 AI 即可。
-- 金额口径：旧 = 0321_OWOR_SUM（Amount 总额、3LabAmount 制造、2ManExp 人工，字段名与内容相反）；
--          回填 = 该账期报表所取的历史运行（RunType H、LEGACY、成功的最大运行号，同 MTC_CA_F_RPT_RUN）的 R_ORDER（CostAmt、AllocMfg 本级制造、AllocLab 本级人工）。
-- “10–40 口径”各按自己的订单类型判断（旧 = 0321_OWOR_SUM.WorType，回填 = R_ORDER.WorType，即 B1 当前类型），与 R02 订单类型筛选一致。
-- 类别（按顺序取第一个符合的）：
--   A 旧表订单号不是数字：回填不取（22_legacy_load.sql 只取数字订单号）
--   N 旧表 DocType 为空（回填按 202 处理），且两边有差异：可能是返工单被当成同号生产订单
--   B 只在旧表   C 只在回填
--   D 订单类型不同：一边在 10–40、另一边不在，R02 按 10–40 筛选时整张订单进出（回填取的是 B1 当前类型）
--   E #28 剔除：本期无完工、制造或人工与旧表不同（回填改回订单自己在 0321_OWOR2 的分摊额）
--   F 制造 / 人工不同（其他）   G 总额不同（其他）
--   R R02 舍入：回填 10–40 各订单总额按 2 位小数显示后相加，与不舍入相加的差
--   Z 合计：旧 10–40 − 回填 10–40（应等于上面各类之和，加舍入）
-- “有完工”列：同类中本期有完工（任一边完工数量 ≠ 0）的订单数和 10–40 总额差，用来区分 R02 按“本期有完工”看时受不受影响。
-- =====================================================================
WITH P AS (SELECT '2024-11' AS "F0", '2026-09' AS "F1" FROM DUMMY),
     H AS (SELECT R."FcCode", MAX(R."RunId") AS "RunId" FROM "MTC_CA_RUN" R, P
            WHERE R."FcCode" BETWEEN P."F0" AND P."F1" AND R."RunType" = 'H' AND R."Scenario" = 'LEGACY' AND R."Status" = 'OK'
            GROUP BY R."FcCode"),
     OLD AS (SELECT S."FcCode", IFNULL(S."DocType", '202') AS "OT",
                    CASE WHEN TO_NVARCHAR(S."WorEntry") LIKE_REGEXPR '^[0-9]+$' THEN TO_INTEGER(S."WorEntry") END AS "OE",
                    MAX(S."WorType") AS "WT", SUM(IFNULL(S."IgnQty", 0)) AS "Rq", SUM(IFNULL(S."Amount", 0)) AS "A",
                    SUM(IFNULL(S."3LabAmount", 0)) AS "F", SUM(IFNULL(S."2ManExp", 0)) AS "L",
                    MAX(CASE WHEN S."DocType" IS NULL THEN 1 ELSE 0 END) AS "NullDT"
               FROM "MTC_COST_0321_OWOR_SUM" S, P
              WHERE S."FcCode" BETWEEN P."F0" AND P."F1"
              GROUP BY S."FcCode", IFNULL(S."DocType", '202'),
                       CASE WHEN TO_NVARCHAR(S."WorEntry") LIKE_REGEXPR '^[0-9]+$' THEN TO_INTEGER(S."WorEntry") END),
     NEW AS (SELECT H."FcCode", O."OrderType" AS "OT", O."OrderEntry" AS "OE", O."WorType" AS "WT", O."RecvQty" AS "Rq",
                    O."CostAmt" AS "A", O."AllocMfg" AS "F", O."AllocLab" AS "L"
               FROM "MTC_CA_R_ORDER" O JOIN H ON O."RunId" = H."RunId"),
     J AS (SELECT IFNULL(O."FcCode", N."FcCode") AS "FC", O."OT" AS "OOT", O."OE" AS "OOE", N."OT" AS "NOT_", O."Rq" AS "ORq",
                  IFNULL(O."NullDT", 0) AS "NullDT",
                  CASE WHEN IFNULL(O."Rq", 0) <> 0 OR IFNULL(N."Rq", 0) <> 0 THEN 1 ELSE 0 END AS "Done",
                  CASE WHEN O."WT" IN ('10', '20', '30', '40') THEN 1 ELSE 0 END AS "OIn",
                  CASE WHEN N."WT" IN ('10', '20', '30', '40') THEN 1 ELSE 0 END AS "NIn",
                  IFNULL(O."A", 0) AS "OA", IFNULL(O."F", 0) AS "OF_", IFNULL(O."L", 0) AS "OL",
                  IFNULL(N."A", 0) AS "NA", IFNULL(N."F", 0) AS "NF", IFNULL(N."L", 0) AS "NL"
             FROM OLD O
             FULL JOIN NEW N ON N."FcCode" = O."FcCode" AND N."OT" = O."OT" AND N."OE" = O."OE"),
     K AS (SELECT J.*,
                  CASE WHEN J."OOT" IS NOT NULL AND J."OOE" IS NULL THEN 'A 旧表订单号不是数字（回填不取）'
                       WHEN J."NullDT" = 1
                            AND (J."NOT_" IS NULL OR J."OIn" <> J."NIn" OR ABS(J."OA" - J."NA") >= 0.005
                                 OR ABS(J."OF_" - J."NF") >= 0.005 OR ABS(J."OL" - J."NL") >= 0.005) THEN 'N 旧表 DocType 为空且有差异'
                       WHEN J."NOT_" IS NULL THEN 'B 只在旧表'
                       WHEN J."OOT" IS NULL THEN 'C 只在回填'
                       WHEN J."OIn" <> J."NIn" THEN 'D 订单类型不同（10–40 内外）'
                       WHEN J."ORq" = 0 AND (ABS(J."OF_" - J."NF") >= 0.005 OR ABS(J."OL" - J."NL") >= 0.005) THEN 'E #28 剔除（本期无完工）'
                       WHEN ABS(J."OF_" - J."NF") >= 0.005 OR ABS(J."OL" - J."NL") >= 0.005 THEN 'F 制造 / 人工不同（其他）'
                       WHEN ABS(J."OA" - J."NA") >= 0.005 THEN 'G 总额不同（其他）'
                  END AS "Cat"
             FROM J)
SELECT "FC" AS "账期", "Cat" AS "类别", COUNT(*) AS "订单数",
       ROUND(SUM("OIn" * "OA" - "NIn" * "NA"), 2) AS "10–40 总额差（旧 − 回填）",
       ROUND(SUM("OIn" * "OF_" - "NIn" * "NF"), 2) AS "10–40 本级制造差",
       ROUND(SUM("OIn" * "OL" - "NIn" * "NL"), 2) AS "10–40 本级人工差",
       SUM("Done") AS "其中有完工·订单数",
       ROUND(SUM("Done" * ("OIn" * "OA" - "NIn" * "NA")), 2) AS "其中有完工·10–40 总额差"
  FROM K WHERE "Cat" IS NOT NULL
 GROUP BY "FC", "Cat"
UNION ALL
SELECT "FC", 'R R02 舍入（2 位小数显示后相加 − 不舍入相加）', COUNT(*),
       ROUND(SUM(ROUND("NA", 2)) - SUM("NA"), 2), ROUND(SUM(ROUND("NF", 2)) - SUM("NF"), 2), ROUND(SUM(ROUND("NL", 2)) - SUM("NL"), 2),
       SUM("Done"), ROUND(SUM("Done" * ROUND("NA", 2)) - SUM("Done" * "NA"), 2)
  FROM K WHERE "NIn" = 1
 GROUP BY "FC"
UNION ALL
SELECT "FC", 'Z 合计（旧 10–40 − 回填 10–40）', COUNT(*),
       ROUND(SUM("OIn" * "OA" - "NIn" * "NA"), 2), ROUND(SUM("OIn" * "OF_" - "NIn" * "NF"), 2), ROUND(SUM("OIn" * "OL" - "NIn" * "NL"), 2),
       SUM("Done"), ROUND(SUM("Done" * ("OIn" * "OA" - "NIn" * "NA")), 2)
  FROM K
 GROUP BY "FC"
 ORDER BY 1, 2;
