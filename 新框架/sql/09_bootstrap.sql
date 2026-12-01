-- =====================================================================
-- 新成本框架 第 1 期：期初承接（设计稿第 7 节，一次性）
-- CALL "MTC_CA_P_BOOTSTRAP"('2026-08');   -- 承接账期 = MTC_CA_C_PARAM.BOOTSTRAP_FC
-- 从旧框架该期结果取物料期末和订单在产品，写 MTC_CA_BOOT_*；之后起始账期（2026-09）的 P20_OPEN 读这些表。
-- 前提：旧框架该期已按月结顺序跑完（含 CO4001 IsInsert='Y'、两次 CO4011 写 ZCP1）。可重复执行。
-- 旧表符号【读代码】：0321_OWOR1 的领料数量、金额为负（出库为负），这里取反为正。
-- 0321_OWOR1 早期行可能没有 DocType，按 202 处理。
-- 物料期末和订单领料的料工费拆分（用户 2026-10-18）：旧框架期末不分料工费，按旧框架截至承接账期最近一个有完工的账期算比例，
-- 写 MTC_CA_BOOT_RATIO；物料期末在这里拆，订单 × 材料在 P20_OPEN 复制到快照时按领用材料的比例拆。
-- =====================================================================
-- BOOT-01（设计稿 Q8）：ZCP1 合计 ≠ ZCP 订单在产品；另列出在产品大于累计领料（累计结转为负）的材料
CREATE OR REPLACE VIEW "MTC_CA_V_BOOT_CHECK" AS
SELECT "FcCode", 'ZCP1≠ZCP' AS "Issue", "OrderType", "OrderEntry", NULL AS "ItemCode",
       IFNULL("Zcp1Wip", 0) AS "Value1", IFNULL("ZcpWip", 0) AS "Value2"
  FROM "MTC_CA_BOOT_ORDER"
 WHERE ABS(IFNULL("Zcp1Wip", 0) - IFNULL("ZcpWip", 0)) > 0.01
UNION ALL
SELECT "FcCode", '在产品>累计领料', "OrderType", "OrderEntry", "ItemCode", "WipAmt", "CumIssueAmt"
  FROM "MTC_CA_BOOT_ORDER_MAT"
 WHERE "CumCarriedAmt" < -0.01
@@
-- 料工费比例（承接 MTC_CA_P_BOOTSTRAP 和历史回填 MTC_CA_P_LEGACY_LOAD 共用；2026-11-02 从 P_BOOTSTRAP 原样抽出，口径不变）
-- 一行 = 一个产品截至 FcCode 的料工费比例（四项合计 1），没有完工记录的物料不在结果里（调用方按 100% 材料处理）
-- 料工费比例（用户 2026-10-18）：每个产品取旧 0321_OWOR_SUM 截至 FcCode、最近一个有完工（IgnQty > 0）的账期，
-- 本期完工成本 1Material / 3LabAmount（制造，CostCode 30）/ 2ManExp（人工，CostCode 40）/ 4WWExp（委外）；旧字段名与内容相反（用户 2026-11-23 指出，原来取反了）。不用返工单（REWORK_WORTYPES，默认 30，领料和产出是同一物料）；
-- 四项有负数或合计 ≤ 0 的账期跳过，往前找。
-- 旧框架把领用的半成品成本整个记在 1Material，新框架四项随物料逐级传递，所以 1Material 再按订单累计领料的金额构成
-- 拆到各领用材料，按材料自己的比例（下层先算）展开；采购件、没有完工记录或还没算出比例的材料按 100% 材料。
CREATE OR REPLACE PROCEDURE "MTC_CA_P_LEGACY_RATIO" (IN FcCode NVARCHAR(10),
    OUT oRatio TABLE ("ItemCode" NVARCHAR(50), "RatioFc" NVARCHAR(10), "RMat" DECIMAL(19,10), "RMfg" DECIMAL(19,10),
                      "RLab" DECIMAL(19,10), "RSub" DECIMAL(19,10), "Basis" NVARCHAR(200)))
LANGUAGE SQLSCRIPT READS SQL DATA AS
BEGIN
    DECLARE i INT;
    DECLARE rwWt NVARCHAR(200);
    rwWt := IFNULL("MTC_CA_F_PARAM"('REWORK_WORTYPES', :FcCode), ',30,');   -- 返工单的订单类型（参数，2026-10-27）
    cand = SELECT "ItemCode", "FcCode" AS "RatioFc", MAX("iLevel") AS "Lv",
                  SUM(IFNULL("1Material", 0)) AS "M", SUM(IFNULL("3LabAmount", 0)) AS "F",
                  SUM(IFNULL("2ManExp", 0)) AS "L", SUM(IFNULL("4WWExp", 0)) AS "S"
             FROM "MTC_COST_0321_OWOR_SUM"
            WHERE "FcCode" <= :FcCode AND LOCATE(:rwWt, ',' || IFNULL("WorType", '') || ',') = 0 AND IFNULL("IgnQty", 0) > 0 AND "ItemCode" IS NOT NULL
            GROUP BY "ItemCode", "FcCode"
           HAVING SUM(IFNULL("1Material", 0)) >= 0 AND SUM(IFNULL("2ManExp", 0)) >= 0
              AND SUM(IFNULL("3LabAmount", 0)) >= 0 AND SUM(IFNULL("4WWExp", 0)) >= 0
              AND SUM(IFNULL("1Material", 0) + IFNULL("2ManExp", 0) + IFNULL("3LabAmount", 0) + IFNULL("4WWExp", 0)) > 0;
    pick = SELECT "ItemCode", "RatioFc", "M", "F", "L", "S", "M" + "F" + "L" + "S" AS "T",
                  CASE WHEN IFNULL("Lv", -1) < 0 THEN 20 ELSE LEAST("Lv", 19) END AS "LvKey"
             FROM (SELECT C.*, ROW_NUMBER() OVER (PARTITION BY C."ItemCode" ORDER BY C."RatioFc" DESC) AS "Rn" FROM :cand C) X
            WHERE X."Rn" = 1;
    ordc = SELECT IFNULL(S."DocType", '202') AS "OrderType", S."WorEntry", S."ItemCode", S."FcCode", IFNULL(S."1Material", 0) AS "M"
             FROM "MTC_COST_0321_OWOR_SUM" S
             JOIN :pick P ON P."ItemCode" = S."ItemCode" AND P."RatioFc" = S."FcCode"
            WHERE LOCATE(:rwWt, ',' || IFNULL(S."WorType", '') || ',') = 0 AND IFNULL(S."IgnQty", 0) > 0;
    -- 订单截至该账期的累计领料（净额为正的材料），0321_OWOR1 金额出库为负
    oiss = SELECT O."OrderType", O."WorEntry", O."FcCode", W."ItemCode" AS "Mat", -SUM(IFNULL(W."Amount", 0)) AS "Amt"
             FROM (SELECT DISTINCT "OrderType", "WorEntry", "FcCode" FROM :ordc) O
             JOIN "MTC_COST_0321_OWOR1" W ON IFNULL(W."DocType", '202') = O."OrderType" AND W."WorEntry" = O."WorEntry" AND W."FcCode" <= O."FcCode"
            GROUP BY O."OrderType", O."WorEntry", O."FcCode", W."ItemCode"
           HAVING -SUM(IFNULL(W."Amount", 0)) > 0;
    otot = SELECT "OrderType", "WorEntry", "FcCode", SUM("Amt") AS "Tot" FROM :oiss GROUP BY "OrderType", "WorEntry", "FcCode";
    -- 产品 × 领用材料的完工材料金额；订单没有领料记录的，完工材料记为直接材料（Mat 为空）
    mix = SELECT O."ItemCode" AS "Prod", I."Mat", SUM(O."M" * I."Amt" / T."Tot") AS "W"
            FROM :ordc O
            JOIN :otot T ON T."OrderType" = O."OrderType" AND T."WorEntry" = O."WorEntry" AND T."FcCode" = O."FcCode"
            JOIN :oiss I ON I."OrderType" = O."OrderType" AND I."WorEntry" = O."WorEntry" AND I."FcCode" = O."FcCode"
           GROUP BY O."ItemCode", I."Mat"
          UNION ALL
          SELECT O."ItemCode", CAST(NULL AS NVARCHAR(50)), SUM(O."M")
            FROM :ordc O
           WHERE NOT EXISTS (SELECT 1 FROM :otot T WHERE T."OrderType" = O."OrderType" AND T."WorEntry" = O."WorEntry" AND T."FcCode" = O."FcCode")
           GROUP BY O."ItemCode";
    -- 下层先算，上层展开时读已算出的下层比例（原来读 MTC_CA_BOOT_RATIO，现在读累积的表变量，结果相同）
    acc = SELECT CAST(NULL AS NVARCHAR(50)) AS "ItemCode", CAST(NULL AS NVARCHAR(10)) AS "RatioFc",
                 CAST(0 AS DECIMAL(19,10)) AS "RMat", CAST(0 AS DECIMAL(19,10)) AS "RMfg",
                 CAST(0 AS DECIMAL(19,10)) AS "RLab", CAST(0 AS DECIMAL(19,10)) AS "RSub", CAST(NULL AS NVARCHAR(200)) AS "Basis"
            FROM DUMMY WHERE 1 = 0;
    i := 0;
    WHILE :i <= 20 DO   -- 按层级从下往上（20 = 层级未知）；沿用 P40 写法用 WHILE
        acc = SELECT * FROM :acc
              UNION ALL
              SELECT P."ItemCode", P."RatioFc",
                     CAST(IFNULL(X."EMat", P."M") / P."T" AS DECIMAL(19,10)), CAST((P."F" + IFNULL(X."EMfg", 0)) / P."T" AS DECIMAL(19,10)),
                     CAST((P."L" + IFNULL(X."ELab", 0)) / P."T" AS DECIMAL(19,10)), CAST((P."S" + IFNULL(X."ESub", 0)) / P."T" AS DECIMAL(19,10)),
                     CAST('旧 0321_OWOR_SUM ' || P."RatioFc" || ' 完工成本，材料按领料逐级展开' AS NVARCHAR(200))
                FROM :pick P
                LEFT JOIN (SELECT A."Prod",
                                  SUM(A."W" * IFNULL(R."RMat", 1)) AS "EMat", SUM(A."W" * IFNULL(R."RMfg", 0)) AS "EMfg",
                                  SUM(A."W" * IFNULL(R."RLab", 0)) AS "ELab", SUM(A."W" * IFNULL(R."RSub", 0)) AS "ESub"
                             FROM :mix A
                             LEFT JOIN :acc R ON R."ItemCode" = A."Mat"
                            GROUP BY A."Prod") X ON X."Prod" = P."ItemCode"
               WHERE P."LvKey" = :i;
        i := :i + 1;
    END WHILE;
    oRatio = SELECT * FROM :acc;
END
@@
CREATE OR REPLACE PROCEDURE "MTC_CA_P_BOOTSTRAP" (IN FcCode NVARCHAR(10))
LANGUAGE SQLSCRIPT AS
BEGIN
    DECLARE d1 DATE;
    DECLARE nItem BIGINT; DECLARE nOrd BIGINT; DECLARE nMat BIGINT; DECLARE nDiff BIGINT;
    DECLARE nRatio BIGINT; DECLARE nSplit BIGINT;
    DECLARE gc INT; DECLARE gm NVARCHAR(2000);
    DECLARE bootFc NVARCHAR(10);
    SELECT MAX(TO_DATE("T_RefDate")) INTO d1 FROM "OFPR" WHERE "Code" = :FcCode;
    IF :d1 IS NULL THEN
        SELECT -1 AS "Code", '账期不存在：' || IFNULL(:FcCode, '') AS "Msg" FROM DUMMY;
        RETURN;
    END IF;
    -- 先把 B1 @MTC_CA_PARAM 抽取到 MTC_CA_C_PARAM（用户 2026-10-29），承接账期以抽取后的 BOOTSTRAP_FC 为准：
    -- 执行台按页面上显示的账期发起，页面是上次抽取的值，B1 改过时这里拦住；任务结束后执行台自动刷新承接账期，再点一次即可
    CALL "MTC_CA_P05_CFG_SYNC"(NULL);
    COMMIT;
    bootFc := "MTC_CA_F_PARAM"('BOOTSTRAP_FC', :FcCode);
    IF IFNULL(:bootFc, '') <> :FcCode THEN
        SELECT -1 AS "Code", '承接账期参数 BOOTSTRAP_FC（已从 B1 @MTC_CA_PARAM 读取）是 ' || IFNULL(:bootFc, '（空）') || '，不是 ' || :FcCode
                             || '；执行台已按新值刷新，确认承接账期后再点一次期初承接' AS "Msg" FROM DUMMY;
        RETURN;
    END IF;
    -- 起始账期已生成凭单时不能重做承接（会改掉已出凭单那期的期初；用户 2026-10-19）
    CALL "MTC_CA_P_PERIOD_GUARD"(:FcCode, 'BOOT', gc, gm);
    IF :gc <> 0 THEN
        SELECT -1 AS "Code", :gm AS "Msg" FROM DUMMY;
        RETURN;
    END IF;

    DELETE FROM "MTC_CA_BOOT_ITEM" WHERE "FcCode" = :FcCode;
    DELETE FROM "MTC_CA_BOOT_ORDER" WHERE "FcCode" = :FcCode;
    DELETE FROM "MTC_CA_BOOT_ORDER_MAT" WHERE "FcCode" = :FcCode;
    DELETE FROM "MTC_CA_BOOT_RATIO" WHERE "FcCode" = :FcCode;
    -- 制造 / 人工已按改正后的口径算（3LabAmount = 制造、2ManExp = 人工，2026-11-23），登记后 MTC_CA_P_BOOT_FIX_MFGLAB 不会再对调
    DELETE FROM "MTC_CA_BOOT_FIX" WHERE "FcCode" = :FcCode;
    INSERT INTO "MTC_CA_BOOT_FIX" ("FcCode", "FixCode", "UserCode", "FixTime", "Msg")
    VALUES (:FcCode, 'MFGLAB', CURRENT_USER, CURRENT_TIMESTAMP, '期初承接按改正后的制造 / 人工口径完成');

    -- 物料期末：先全部记材料，下面有料工费比例的再拆分
    -- 0301 每个物料按 MTC_COST_0101_COSTTYPE 每个成本类型一行，0302 回写期末数量时不分成本类型，各行数量相同；
    -- 旧代码只用 CostCode='20' 这一行（金额也只写在这一行），所以只取这一行，不能各行相加（2026-10-13）
    INSERT INTO "MTC_CA_BOOT_ITEM" ("FcCode", "ItemCode", "Qty", "MatAmt", "Amount", "Src", "LoadTime")
    SELECT :FcCode, "ItemCode", SUM(IFNULL("QM_Qty", 0)), SUM(IFNULL("QM_Amount", 0)), SUM(IFNULL("QM_Amount", 0)),
           '旧 0301 期末；没有完工记录，全部记材料', CURRENT_TIMESTAMP
      FROM "MTC_COST_0301_INVNT"
     WHERE "FcCode" = :FcCode AND "CostCode" = '20'
     GROUP BY "ItemCode"
    HAVING SUM(IFNULL("QM_Qty", 0)) <> 0 OR SUM(IFNULL("QM_Amount", 0)) <> 0;
    nItem := ::ROWCOUNT;

    -- 料工费比例（用户 2026-10-18）：算法在 MTC_CA_P_LEGACY_RATIO（2026-11-02 抽出，历史回填共用，口径不变）
    CALL "MTC_CA_P_LEGACY_RATIO"(:FcCode, rat);
    INSERT INTO "MTC_CA_BOOT_RATIO" ("FcCode", "ItemCode", "RatioFc", "RMat", "RMfg", "RLab", "RSub", "Basis", "LoadTime")
    SELECT :FcCode, "ItemCode", "RatioFc", "RMat", "RMfg", "RLab", "RSub", "Basis", CURRENT_TIMESTAMP FROM :rat;
    SELECT COUNT(*) INTO nRatio FROM "MTC_CA_BOOT_RATIO" WHERE "FcCode" = :FcCode;

    -- 物料期末按比例拆分：制造、人工、委外四舍五入到分，材料 = 金额 − 其余三项（合计不变）
    UPDATE T0 SET T0."MfgAmt" = ROUND(T0."Amount" * R."RMfg", 2), T0."LabAmt" = ROUND(T0."Amount" * R."RLab", 2),
                  T0."SubAmt" = ROUND(T0."Amount" * R."RSub", 2),
                  T0."MatAmt" = T0."Amount" - ROUND(T0."Amount" * R."RMfg", 2) - ROUND(T0."Amount" * R."RLab", 2) - ROUND(T0."Amount" * R."RSub", 2),
                  T0."Src" = '旧 0301 期末；料工费按旧框架 ' || R."RatioFc" || ' 完工比例拆分（MTC_CA_BOOT_RATIO）'
      FROM "MTC_CA_BOOT_ITEM" T0
      JOIN "MTC_CA_BOOT_RATIO" R ON R."FcCode" = T0."FcCode" AND R."ItemCode" = T0."ItemCode"
     WHERE T0."FcCode" = :FcCode;
    nSplit := ::ROWCOUNT;

    -- 截至承接账期期末仍未关闭的订单。按期末当时的状态看：期末之后才取消的也算（取消日期取 UpdateDate，用户 2026-11-04）
    ord = SELECT '202' AS "OrderType", "DocEntry" AS "OrderEntry"
            FROM "OWOR"
           WHERE ("Status" <> 'C' OR TO_DATE("UpdateDate") > :d1) AND IFNULL(TO_DATE("PostDate"), :d1) <= :d1
             AND NOT ("Status" = 'L' AND IFNULL(TO_DATE("CloseDate"), :d1) <= :d1)
          UNION ALL
          SELECT 'MTC_OWOR', "DocEntry"
            FROM "@MTC_OWOR"
           WHERE ("U_Status" <> 'C' OR TO_DATE("UpdateDate") > :d1) AND IFNULL(TO_DATE("U_PostDate"), :d1) <= :d1
             AND NOT ("U_Status" = 'L' AND IFNULL(TO_DATE("U_CloseDate"), :d1) <= :d1);

    issue = SELECT IFNULL("DocType", '202') AS "OrderType", TO_INTEGER("WorEntry") AS "OrderEntry", "ItemCode",
                   -SUM(IFNULL("IgeQty", 0)) AS "Qty", -SUM(IFNULL("Amount", 0)) AS "Amt"
              FROM "MTC_COST_0321_OWOR1"
             WHERE "FcCode" <= :FcCode AND "WorEntry" LIKE_REGEXPR '^[0-9]+$'
             GROUP BY IFNULL("DocType", '202'), TO_INTEGER("WorEntry"), "ItemCode";
    wip = SELECT "DocType" AS "OrderType", "WorEntry" AS "OrderEntry", "ItemCode",
                 SUM(IFNULL("Quantity", 0)) AS "Qty", SUM(IFNULL("Amount", 0)) AS "Amt"
            FROM "MTC_COST_0322_OWOR_ZCP1"
           WHERE "FcCode" = :FcCode
           GROUP BY "DocType", "WorEntry", "ItemCode";

    INSERT INTO "MTC_CA_BOOT_ORDER_MAT" ("FcCode", "OrderType", "OrderEntry", "ItemCode", "CumIssueQty", "CumIssueAmt",
                                         "WipQty", "WipAmt", "CumCarriedAmt", "LoadTime")
    SELECT :FcCode, K."OrderType", K."OrderEntry", K."ItemCode",
           IFNULL(I."Qty", 0), IFNULL(I."Amt", 0), IFNULL(W."Qty", 0), IFNULL(W."Amt", 0),
           IFNULL(I."Amt", 0) - IFNULL(W."Amt", 0), CURRENT_TIMESTAMP
      FROM (SELECT "OrderType", "OrderEntry", "ItemCode" FROM :issue
            UNION
            SELECT "OrderType", "OrderEntry", "ItemCode" FROM :wip) K
      JOIN :ord O ON O."OrderType" = K."OrderType" AND O."OrderEntry" = K."OrderEntry"
      LEFT JOIN :issue I ON I."OrderType" = K."OrderType" AND I."OrderEntry" = K."OrderEntry" AND I."ItemCode" = K."ItemCode"
      LEFT JOIN :wip W ON W."OrderType" = K."OrderType" AND W."OrderEntry" = K."OrderEntry" AND W."ItemCode" = K."ItemCode";
    nMat := ::ROWCOUNT;

    INSERT INTO "MTC_CA_BOOT_ORDER" ("FcCode", "OrderType", "OrderEntry", "CumRecvQty", "ZcpWip", "Zcp1Wip", "LoadTime")
    SELECT :FcCode, O."OrderType", O."OrderEntry", IFNULL(R."Qty", 0), Z."Wip",
           (SELECT SUM(W."Amt") FROM :wip W WHERE W."OrderType" = O."OrderType" AND W."OrderEntry" = O."OrderEntry"),
           CURRENT_TIMESTAMP
      FROM :ord O
      LEFT JOIN (SELECT IFNULL("DocType", '202') AS "OrderType", TO_INTEGER("WorEntry") AS "OrderEntry", SUM(IFNULL("IgnQty", 0)) AS "Qty"
                   FROM "MTC_COST_0321_OWOR"
                  WHERE "FcCode" <= :FcCode AND TO_NVARCHAR("WorEntry") LIKE_REGEXPR '^[0-9]+$'
                  GROUP BY IFNULL("DocType", '202'), TO_INTEGER("WorEntry")) R
        ON R."OrderType" = O."OrderType" AND R."OrderEntry" = O."OrderEntry"
      LEFT JOIN (SELECT "DocType", "WorEntry", SUM(IFNULL("在产品新", 0)) AS "Wip"
                   FROM "MTC_COST_0322_OWOR_ZCP"
                  WHERE "期间" = :FcCode
                  GROUP BY "DocType", "WorEntry") Z
        ON Z."DocType" = O."OrderType" AND Z."WorEntry" = O."OrderEntry"
     WHERE R."OrderEntry" IS NOT NULL OR Z."WorEntry" IS NOT NULL
        OR EXISTS (SELECT 1 FROM "MTC_CA_BOOT_ORDER_MAT" M
                    WHERE M."FcCode" = :FcCode AND M."OrderType" = O."OrderType" AND M."OrderEntry" = O."OrderEntry");
    nOrd := ::ROWCOUNT;

    SELECT COUNT(*) INTO nDiff FROM "MTC_CA_V_BOOT_CHECK" WHERE "FcCode" = :FcCode;

    SELECT 0 AS "Code",
           '期初承接完成：物料 ' || :nItem || ' 个（其中 ' || :nSplit || ' 个按旧框架完工比例拆分料工费，其余全部记材料；比例见 MTC_CA_BOOT_RATIO，共 '
           || :nRatio || ' 个物料），订单 ' || :nOrd || ' 张，订单 × 材料 ' || :nMat || ' 行；'
           || CASE WHEN :nDiff = 0 THEN '各项核对一致' ELSE :nDiff || ' 项需要核对，见 MTC_CA_V_BOOT_CHECK' END AS "Msg"
      FROM DUMMY;
END
@@
-- =====================================================================
-- 承接数据制造 / 人工对调（用户 2026-11-23）：MTC_CA_P_LEGACY_RATIO 原来把旧 2ManExp（人工）当制造、3LabAmount（制造）当人工，
-- 已执行的承接里 BOOT_RATIO 的 RMfg / RLab、BOOT_ITEM 的 MfgAmt / LabAmt 是对调的。比例算法里制造、人工完全对称，
-- 对调两列 = 用改正后的代码重新承接，而且不重读旧表和 B1，数量、金额、材料、委外都不变。
-- 起始账期已生成凭单时也允许（不过 MTC_CA_P_PERIOD_GUARD）：已结账那期的期初在取快照时已复制，改承接表不影响它的结果；
-- 之后用 MTC_CA_P_OPEN_MIX_SET 修正下一期期初。BOOT_FIX 有 MFGLAB 时拒绝（已对调过，或承接是用改正后的代码做的）。
-- CALL "MTC_CA_P_BOOT_FIX_MFGLAB"('2026-09', 'manager');
-- =====================================================================
CREATE OR REPLACE PROCEDURE "MTC_CA_P_BOOT_FIX_MFGLAB" (IN FcCode NVARCHAR(10), IN UserCode NVARCHAR(50))
LANGUAGE SQLSCRIPT AS
BEGIN
    DECLARE n BIGINT; DECLARE nR BIGINT; DECLARE nI BIGINT;
    SELECT COUNT(*) INTO n FROM "MTC_CA_BOOT_FIX" WHERE "FcCode" = IFNULL(:FcCode, '') AND "FixCode" = 'MFGLAB';
    IF :n > 0 THEN
        SELECT -1 AS "Code", IFNULL(:FcCode, '') || ' 的承接数据制造 / 人工已是正确口径（已对调过，或承接是用改正后的代码做的），不再对调' AS "Msg" FROM DUMMY;
        RETURN;
    END IF;
    SELECT COUNT(*) INTO n FROM "MTC_CA_BOOT_RATIO" WHERE "FcCode" = IFNULL(:FcCode, '');
    IF :n = 0 THEN
        SELECT -1 AS "Code", IFNULL(:FcCode, '') || ' 没有期初承接比例（MTC_CA_BOOT_RATIO），不用对调' AS "Msg" FROM DUMMY;
        RETURN;
    END IF;
    -- SET 右边取更新前的值，两列互换
    UPDATE "MTC_CA_BOOT_RATIO" SET "RMfg" = "RLab", "RLab" = "RMfg" WHERE "FcCode" = :FcCode;
    nR := ::ROWCOUNT;
    UPDATE "MTC_CA_BOOT_ITEM" SET "MfgAmt" = "LabAmt", "LabAmt" = "MfgAmt" WHERE "FcCode" = :FcCode AND ("MfgAmt" <> 0 OR "LabAmt" <> 0);
    nI := ::ROWCOUNT;
    INSERT INTO "MTC_CA_BOOT_FIX" ("FcCode", "FixCode", "UserCode", "FixTime", "Msg")
    VALUES (:FcCode, 'MFGLAB', :UserCode, CURRENT_TIMESTAMP, '制造 / 人工对调：比例 ' || :nR || ' 行，物料期初 ' || :nI || ' 行');
    SELECT 0 AS "Code",
           :FcCode || ' 承接数据制造 / 人工已对调：比例 ' || :nR || ' 个物料，物料期初 ' || :nI || ' 个（数量、金额不变）。'
           || '已结账的账期不受影响；对它做一次模拟运行，再用 MTC_CA_P_OPEN_MIX_SET 修正下一期期初' AS "Msg"
      FROM DUMMY;
END
@@
-- =====================================================================
-- 期初构成修正（用户 2026-11-23）：上期已结账、不能重算，但它的期末四项构成有误（如承接制造 / 人工对调）时，
-- 对上期做一次模拟运行（场景不设假设即可），本过程把模拟的期末构成复制到 MTC_CA_OPEN_MIX_ITEM / _OM；
-- 本期取期初（P20_OPEN）时数量、金额仍取上期正式结果，四项按模拟结果的比例重新拆分。本期重新计算后生效。
-- SrcRunId 传 NULL = 取消。本期已生成凭单时拒绝。数量或金额与上期正式结果不一致的物料数在返回信息里报出（构成照样按比例取）。
-- CALL "MTC_CA_P_OPEN_MIX_SET"('2026-11', <10 月模拟运行号>, '承接制造 / 人工对调修正', 'manager');
-- =====================================================================
CREATE OR REPLACE PROCEDURE "MTC_CA_P_OPEN_MIX_SET" (IN FcCode NVARCHAR(10), IN SrcRunId BIGINT, IN Reason NVARCHAR(500), IN UserCode NVARCHAR(50))
LANGUAGE SQLSCRIPT AS
BEGIN
    DECLARE prev NVARCHAR(10); DECLARE st NVARCHAR(10); DECLARE prevRun BIGINT;
    DECLARE sFc NVARCHAR(10); DECLARE sRt NVARCHAR(1); DECLARE sSt NVARCHAR(10);
    DECLARE nI BIGINT; DECLARE nO BIGINT; DECLARE nDiff BIGINT; DECLARE n BIGINT;
    DECLARE msg NVARCHAR(1000);
    SELECT COUNT(*) INTO n FROM "OFPR" WHERE "Code" = IFNULL(:FcCode, '');
    IF :n = 0 THEN
        SELECT -1 AS "Code", '账期不存在：' || IFNULL(:FcCode, '') AS "Msg" FROM DUMMY;
        RETURN;
    END IF;
    SELECT MAX("Status") INTO st FROM "MTC_CA_PERIOD" WHERE "FcCode" = :FcCode;
    IF IFNULL(:st, '') = 'POSTED' THEN
        SELECT -1 AS "Code", :FcCode || ' 已生成凭单，不能再改期初' AS "Msg" FROM DUMMY;
        RETURN;
    END IF;
    IF :SrcRunId IS NULL THEN
        DELETE FROM "MTC_CA_OPEN_MIX" WHERE "FcCode" = :FcCode;
        DELETE FROM "MTC_CA_OPEN_MIX_ITEM" WHERE "FcCode" = :FcCode;
        DELETE FROM "MTC_CA_OPEN_MIX_OM" WHERE "FcCode" = :FcCode;
        SELECT 0 AS "Code", :FcCode || ' 已取消期初构成修正，重新计算后期初按上期正式结果' AS "Msg" FROM DUMMY;
        RETURN;
    END IF;
    SELECT MAX("Code") INTO prev FROM "OFPR" WHERE "Code" < :FcCode;
    SELECT MAX("FcCode"), MAX("RunType"), MAX("Status") INTO sFc, sRt, sSt FROM "MTC_CA_RUN" WHERE "RunId" = :SrcRunId;
    IF IFNULL(:sFc, '') <> IFNULL(:prev, '') OR IFNULL(:sRt, '') <> 'S' OR IFNULL(:sSt, '') <> 'OK' THEN
        SELECT -1 AS "Code", '运行 #' || :SrcRunId || ' 不是上期 ' || IFNULL(:prev, '（无）') || ' 成功的模拟运行（账期 ' || IFNULL(:sFc, '?')
                             || '，类型 ' || IFNULL(:sRt, '?') || '，状态 ' || IFNULL(:sSt, '?') || '）' AS "Msg" FROM DUMMY;
        RETURN;
    END IF;
    -- 上期取期初的正式运行，规则同 P20_OPEN
    SELECT MAX("PostRunId") INTO prevRun FROM "MTC_CA_PERIOD" WHERE "FcCode" = :prev AND "Status" = 'POSTED';
    IF :prevRun IS NULL THEN
        SELECT MAX("RunId") INTO prevRun FROM "MTC_CA_RUN" WHERE "FcCode" = :prev AND "RunType" = 'F' AND "Scenario" = '' AND "Status" = 'OK';
    END IF;
    IF :prevRun IS NULL THEN
        SELECT -1 AS "Code", '上期 ' || :prev || ' 没有成功的正式运行，期初本来就取不到' AS "Msg" FROM DUMMY;
        RETURN;
    END IF;
    SELECT COUNT(*) INTO n FROM "MTC_CA_R_ITEM" WHERE "RunId" = :SrcRunId;
    IF :n = 0 THEN
        SELECT -1 AS "Code", '模拟运行 #' || :SrcRunId || ' 的结果明细已被清理（同场景以后又成功模拟过），请重新模拟' AS "Msg" FROM DUMMY;
        RETURN;
    END IF;

    DELETE FROM "MTC_CA_OPEN_MIX" WHERE "FcCode" = :FcCode;
    DELETE FROM "MTC_CA_OPEN_MIX_ITEM" WHERE "FcCode" = :FcCode;
    DELETE FROM "MTC_CA_OPEN_MIX_OM" WHERE "FcCode" = :FcCode;
    INSERT INTO "MTC_CA_OPEN_MIX_ITEM" ("FcCode", "ItemCode", "Qty", "Mat", "Mfg", "Lab", "Sub")
    SELECT :FcCode, "ItemCode", "EndQty", "EndMat", "EndMfg", "EndLab", "EndSub"
      FROM "MTC_CA_R_ITEM"
     WHERE "RunId" = :SrcRunId AND ("EndQty" <> 0 OR "EndMat" <> 0 OR "EndMfg" <> 0 OR "EndLab" <> 0 OR "EndSub" <> 0);
    nI := ::ROWCOUNT;
    -- 订单 × 材料：口径同 P20_OPEN（累计领料 = 期初累计 + 本期领料；累计结转 = 期初累计 + 结转 + 关单差异；本期关单的不带入）
    INSERT INTO "MTC_CA_OPEN_MIX_OM" ("FcCode", "OrderType", "OrderEntry", "ItemCode",
                                      "IssMat", "IssMfg", "IssLab", "IssSub", "CarMat", "CarMfg", "CarLab", "CarSub")
    SELECT :FcCode, M."OrderType", M."OrderEntry", M."ItemCode",
           M."OpenIssMat" + M."IssMat", M."OpenIssMfg" + M."IssMfg", M."OpenIssLab" + M."IssLab", M."OpenIssSub" + M."IssSub",
           M."OpenCarMat" + M."CarMat" + M."ClsMat", M."OpenCarMfg" + M."CarMfg" + M."ClsMfg",
           M."OpenCarLab" + M."CarLab" + M."ClsLab", M."OpenCarSub" + M."CarSub" + M."ClsSub"
      FROM "MTC_CA_R_ORDER_MAT" M
      JOIN "MTC_CA_R_ORDER" O ON O."RunId" = M."RunId" AND O."OrderType" = M."OrderType" AND O."OrderEntry" = M."OrderEntry"
     WHERE M."RunId" = :SrcRunId AND O."ClosedInFc" = 'N';
    nO := ::ROWCOUNT;
    -- 模拟与正式的数量、金额应一致（只是构成不同）；不一致说明上期结账后 B1 单据有变动，构成仍按比例取，报出个数供核对
    SELECT COUNT(*) INTO nDiff
      FROM (SELECT "ItemCode", "EndQty" AS "Q", "EndAmount" AS "A" FROM "MTC_CA_R_ITEM" WHERE "RunId" = :prevRun AND ("EndQty" <> 0 OR "EndAmount" <> 0)) F
      FULL JOIN (SELECT "ItemCode", "Qty" AS "Q", "Mat" + "Mfg" + "Lab" + "Sub" AS "A" FROM "MTC_CA_OPEN_MIX_ITEM" WHERE "FcCode" = :FcCode) S
        ON S."ItemCode" = F."ItemCode"
     WHERE ABS(IFNULL(F."Q", 0) - IFNULL(S."Q", 0)) > 0.000001 OR ABS(IFNULL(F."A", 0) - IFNULL(S."A", 0)) > 0.05;
    msg := :FcCode || ' 期初构成改取上期模拟运行 #' || :SrcRunId || '：物料 ' || :nI || ' 个，订单 × 材料 ' || :nO || ' 行；'
           || CASE WHEN :nDiff = 0 THEN '数量、金额与上期正式运行 #' || :prevRun || ' 一致'
                   ELSE :nDiff || ' 个物料的数量或金额与上期正式运行 #' || :prevRun || ' 不一致（上期结账后单据有变动？），构成仍按比例取' END
           || '。重新计算 ' || :FcCode || ' 后生效';
    INSERT INTO "MTC_CA_OPEN_MIX" ("FcCode", "SrcRunId", "PrevRunId", "Reason", "UserCode", "SetTime", "Msg")
    VALUES (:FcCode, :SrcRunId, :prevRun, :Reason, :UserCode, CURRENT_TIMESTAMP, :msg);
    SELECT 0 AS "Code", :msg AS "Msg" FROM DUMMY;
END
