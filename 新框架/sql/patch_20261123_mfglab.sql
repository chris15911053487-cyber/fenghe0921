-- 2026-11-23（用户）制造 / 人工口径修正，离线写的，还没编译。
-- 1. 旧 0321_OWOR_SUM 的 3LabAmount 是制造（CostCode 30）、2ManExp 是人工（CostCode 40），字段名与内容相反；
--    承接料工费比例 MTC_CA_P_LEGACY_RATIO 和历史回填 MTC_CA_P_LEGACY_LOAD1 原来取反了。
-- 2. 历史回填剔除旧框架缺陷 #28：本期无完工订单被重复计入的同号订单制造 / 人工（LEGACY_LOAD1；核对 22_legacy_verify.sql L02 同步改）。
-- 3. 2026-10 已结账：承接表就地对调（MTC_CA_P_BOOT_FIX_MFGLAB），10 月做一次模拟，11 月期初按模拟构成拆分（MTC_CA_P_OPEN_MIX_SET + P20_OPEN）。
-- 本文件：新表 4 张（06）、P20_OPEN（07）、LEGACY_RATIO / P_BOOTSTRAP / BOOT_FIX_MFGLAB / OPEN_MIX_SET（09）、LEGACY_LOAD1（22），定义同源文件。
-- 部署后步骤见 待办事项.md “〇-00000000”。
-- 期初构成修正（用户 2026-11-23）：承接比例的制造 / 人工取反（旧 3LabAmount = 制造、2ManExp = 人工），起始账期 2026-10 已结账不能重算，
-- 承接表就地对调两列（MTC_CA_P_BOOT_FIX_MFGLAB，记在 BOOT_FIX），再对已结账的上期做一次模拟运行，下一期取期初时按模拟结果的四项比例拆分（MTC_CA_OPEN_MIX）
CREATE COLUMN TABLE "MTC_CA_BOOT_FIX" (
    "FcCode"     NVARCHAR(10)   NOT NULL,       -- 承接账期
    "FixCode"    NVARCHAR(20)   NOT NULL,       -- MFGLAB：制造 / 人工已是正确口径（对调过，或承接用改正后的代码做的）
    "UserCode"   NVARCHAR(50),
    "FixTime"    TIMESTAMP,
    "Msg"        NVARCHAR(500),
    PRIMARY KEY ("FcCode", "FixCode")
)
@@
COMMENT ON TABLE "MTC_CA_BOOT_FIX" IS '期初承接数据的修正记录（防止重复修正；重新承接时清空并按新代码登记）'
@@
CREATE COLUMN TABLE "MTC_CA_OPEN_MIX" (
    "FcCode"     NVARCHAR(10)   NOT NULL,       -- 要修正期初构成的账期
    "SrcRunId"   BIGINT         NOT NULL,       -- 上期的模拟运行（构成取它）
    "PrevRunId"  BIGINT,                        -- 设置时上期取期初的正式运行（数量、金额仍取它）
    "Reason"     NVARCHAR(500),
    "UserCode"   NVARCHAR(50),
    "SetTime"    TIMESTAMP,
    "Msg"        NVARCHAR(1000),
    PRIMARY KEY ("FcCode")
)
@@
COMMENT ON TABLE "MTC_CA_OPEN_MIX" IS '期初构成修正：该账期取期初时，四项比例改取上期指定模拟运行的期末构成（数量、金额不变）'
@@
CREATE COLUMN TABLE "MTC_CA_OPEN_MIX_ITEM" (
    "FcCode"     NVARCHAR(10)   NOT NULL,
    "ItemCode"   NVARCHAR(50)   NOT NULL,
    "Qty"        DECIMAL(19,6)  NOT NULL DEFAULT 0,
    "Mat"        DECIMAL(19,6)  NOT NULL DEFAULT 0,
    "Mfg"        DECIMAL(19,6)  NOT NULL DEFAULT 0,
    "Lab"        DECIMAL(19,6)  NOT NULL DEFAULT 0,
    "Sub"        DECIMAL(19,6)  NOT NULL DEFAULT 0,
    PRIMARY KEY ("FcCode", "ItemCode")
)
@@
COMMENT ON TABLE "MTC_CA_OPEN_MIX_ITEM" IS '期初构成修正：设置时从模拟运行复制的物料期末四项（模拟结果以后被清理也不影响）'
@@
CREATE COLUMN TABLE "MTC_CA_OPEN_MIX_OM" (
    "FcCode"     NVARCHAR(10)   NOT NULL,
    "OrderType"  NVARCHAR(20)   NOT NULL,
    "OrderEntry" INTEGER        NOT NULL,
    "ItemCode"   NVARCHAR(50)   NOT NULL,
    "IssMat" DECIMAL(19,6) NOT NULL DEFAULT 0, "IssMfg" DECIMAL(19,6) NOT NULL DEFAULT 0,
    "IssLab" DECIMAL(19,6) NOT NULL DEFAULT 0, "IssSub" DECIMAL(19,6) NOT NULL DEFAULT 0,
    "CarMat" DECIMAL(19,6) NOT NULL DEFAULT 0, "CarMfg" DECIMAL(19,6) NOT NULL DEFAULT 0,
    "CarLab" DECIMAL(19,6) NOT NULL DEFAULT 0, "CarSub" DECIMAL(19,6) NOT NULL DEFAULT 0,
    PRIMARY KEY ("FcCode", "OrderType", "OrderEntry", "ItemCode")
)
@@
COMMENT ON TABLE "MTC_CA_OPEN_MIX_OM" IS '期初构成修正：设置时从模拟运行复制的订单 × 材料累计领料 / 累计结转四项（口径同 P20_OPEN）'
@@
CREATE OR REPLACE PROCEDURE "MTC_CA_P20_OPEN" (IN RunId BIGINT, OUT RowCnt BIGINT, OUT Msg NVARCHAR(500))
LANGUAGE SQLSCRIPT AS
BEGIN
    DECLARE fc NVARCHAR(10); DECLARE rt NVARCHAR(1); DECLARE scen NVARCHAR(30); DECLARE d0 DATE; DECLARE d1 DATE;
    DECLARE prev NVARCHAR(10); DECLARE boot NVARCHAR(10);
    DECLARE prevRun BIGINT;
    DECLARE n BIGINT; DECLARE nMixI BIGINT; DECLARE nMixO BIGINT; DECLARE mixRun BIGINT;
    CALL "MTC_CA_P_RUN_CTX"(:RunId, fc, rt, scen, d0, d1);
    SELECT MAX("Code") INTO prev FROM "OFPR" WHERE "Code" < :fc;
    boot := "MTC_CA_F_PARAM"('BOOTSTRAP_FC', :fc);
    RowCnt := 0;

    IF :prev = :boot THEN
        INSERT INTO "MTC_CA_S_OPEN" ("FcCode", "RunType", "Scenario", "RunId", "ItemCode", "Qty",
                                     "MatAmt", "MfgAmt", "LabAmt", "SubAmt", "Amount", "Src")
        SELECT :fc, :rt, :scen, :RunId, "ItemCode", "Qty", "MatAmt", "MfgAmt", "LabAmt", "SubAmt", "Amount", 'BOOT'
          FROM "MTC_CA_BOOT_ITEM" WHERE "FcCode" = :boot;
        RowCnt := ::ROWCOUNT;

        -- 订单 × 材料：旧框架不分料工费，按领用材料的承接比例（MTC_CA_BOOT_RATIO）拆分，没有比例的全部记材料（用户 2026-10-18）；
        -- 制造、人工、委外四舍五入到分，材料 = 金额 − 其余三项
        INSERT INTO "MTC_CA_S_ORDER_OPEN" ("FcCode", "RunType", "Scenario", "RunId", "OrderType", "OrderEntry", "ItemCode",
                                           "CumIssueQty", "CumIssueMat", "CumIssueMfg", "CumIssueLab", "CumIssueSub",
                                           "CumCarriedMat", "CumCarriedMfg", "CumCarriedLab", "CumCarriedSub", "Src")
        SELECT :fc, :rt, :scen, :RunId, B."OrderType", B."OrderEntry", B."ItemCode", B."CumIssueQty",
               B."CumIssueAmt" - ROUND(B."CumIssueAmt" * IFNULL(R."RMfg", 0), 2) - ROUND(B."CumIssueAmt" * IFNULL(R."RLab", 0), 2)
                               - ROUND(B."CumIssueAmt" * IFNULL(R."RSub", 0), 2),
               ROUND(B."CumIssueAmt" * IFNULL(R."RMfg", 0), 2), ROUND(B."CumIssueAmt" * IFNULL(R."RLab", 0), 2),
               ROUND(B."CumIssueAmt" * IFNULL(R."RSub", 0), 2),
               B."CumCarriedAmt" - ROUND(B."CumCarriedAmt" * IFNULL(R."RMfg", 0), 2) - ROUND(B."CumCarriedAmt" * IFNULL(R."RLab", 0), 2)
                                 - ROUND(B."CumCarriedAmt" * IFNULL(R."RSub", 0), 2),
               ROUND(B."CumCarriedAmt" * IFNULL(R."RMfg", 0), 2), ROUND(B."CumCarriedAmt" * IFNULL(R."RLab", 0), 2),
               ROUND(B."CumCarriedAmt" * IFNULL(R."RSub", 0), 2),
               'BOOT'
          FROM "MTC_CA_BOOT_ORDER_MAT" B
          LEFT JOIN "MTC_CA_BOOT_RATIO" R ON R."FcCode" = B."FcCode" AND R."ItemCode" = B."ItemCode"
         WHERE B."FcCode" = :boot;
        n := ::ROWCOUNT;
        RowCnt := :RowCnt + :n;

        UPDATE T0 SET T0."PrevRecvQty" = T1."CumRecvQty"
          FROM "MTC_CA_S_ORDER" T0
          JOIN "MTC_CA_BOOT_ORDER" T1 ON T1."FcCode" = :boot AND T1."OrderType" = T0."OrderType" AND T1."OrderEntry" = T0."OrderEntry"
         WHERE T0."RunId" = :RunId;
        Msg := '期初取自承接账期 ' || :boot;
    ELSE
        -- 上期已生成凭单时取凭单所用的那次运行（账期状态 MTC_CA_PERIOD，2026-10-19）；
        -- 否则取上期最近一次成功的正式运行（只有它保留明细；上期未生成凭单时 P00 已警告）
        SELECT MAX("PostRunId") INTO prevRun FROM "MTC_CA_PERIOD" WHERE "FcCode" = :prev AND "Status" = 'POSTED';
        IF :prevRun IS NULL THEN
            SELECT MAX("RunId") INTO prevRun FROM "MTC_CA_RUN"
             WHERE "FcCode" = :prev AND "RunType" = 'F' AND "Scenario" = '' AND "Status" = 'OK';
        END IF;
        IF :prevRun IS NULL THEN
            Msg := '上期 ' || IFNULL(:prev, '（无）') || ' 没有成功的正式运行，请先计算上期';
        ELSE
            -- 物料：上期期末数量和四项金额
            INSERT INTO "MTC_CA_S_OPEN" ("FcCode", "RunType", "Scenario", "RunId", "ItemCode", "Qty",
                                         "MatAmt", "MfgAmt", "LabAmt", "SubAmt", "Amount", "Src")
            SELECT :fc, :rt, :scen, :RunId, "ItemCode", "EndQty", "EndMat", "EndMfg", "EndLab", "EndSub",
                   "EndMat" + "EndMfg" + "EndLab" + "EndSub", 'PREV'
              FROM "MTC_CA_R_ITEM"
             WHERE "RunId" = :prevRun
               AND ("EndQty" <> 0 OR "EndMat" <> 0 OR "EndMfg" <> 0 OR "EndLab" <> 0 OR "EndSub" <> 0);
            RowCnt := ::ROWCOUNT;

            -- 订单 × 材料（含 '#SUBFEE' 委外加工费）：累计领料 = 上期期初累计 + 上期领料；累计结转 = 上期期初累计 + 上期结转 + 关单差异
            -- （即累计领料 − 累计结转 = 上期期末在产品）。上期按关单处理的订单（ClosedInFc = 'Y'）在产品已转关单差异，不再带入；
            -- 未关闭订单的行全部带入（在产品为 0 的也带，结转比例按累计数算）
            INSERT INTO "MTC_CA_S_ORDER_OPEN" ("FcCode", "RunType", "Scenario", "RunId", "OrderType", "OrderEntry", "ItemCode",
                                               "CumIssueQty", "CumIssueMat", "CumIssueMfg", "CumIssueLab", "CumIssueSub",
                                               "CumCarriedMat", "CumCarriedMfg", "CumCarriedLab", "CumCarriedSub", "Src")
            SELECT :fc, :rt, :scen, :RunId, M."OrderType", M."OrderEntry", M."ItemCode",
                   M."OpenIssQty" + M."IssQty",
                   M."OpenIssMat" + M."IssMat", M."OpenIssMfg" + M."IssMfg", M."OpenIssLab" + M."IssLab", M."OpenIssSub" + M."IssSub",
                   M."OpenCarMat" + M."CarMat" + M."ClsMat", M."OpenCarMfg" + M."CarMfg" + M."ClsMfg",
                   M."OpenCarLab" + M."CarLab" + M."ClsLab", M."OpenCarSub" + M."CarSub" + M."ClsSub",
                   'PREV'
              FROM "MTC_CA_R_ORDER_MAT" M
              JOIN "MTC_CA_R_ORDER" O ON O."RunId" = M."RunId" AND O."OrderType" = M."OrderType" AND O."OrderEntry" = M."OrderEntry"
             WHERE M."RunId" = :prevRun AND O."ClosedInFc" = 'N';
            n := ::ROWCOUNT;
            RowCnt := :RowCnt + :n;

            -- 订单累计入库数 = 上期的截至上期累计 + 上期入库
            UPDATE T0 SET T0."PrevRecvQty" = T1."PrevRecvQty" + T1."RecvQty"
              FROM "MTC_CA_S_ORDER" T0
              JOIN "MTC_CA_R_ORDER" T1 ON T1."RunId" = :prevRun AND T1."OrderType" = T0."OrderType" AND T1."OrderEntry" = T0."OrderEntry"
             WHERE T0."RunId" = :RunId;
            Msg := '期初取自上期 ' || :prev || ' 正式运行 #' || :prevRun;

            -- 期初构成修正（MTC_CA_OPEN_MIX，用户 2026-11-23）：上期已结账、构成有误时，四项改按上期模拟运行的比例拆分；
            -- 数量、金额仍是上期正式结果。制造、人工、委外四舍五入到分，材料 = 合计 − 其余三项；模拟里没有或合计为 0 的不动
            SELECT COUNT(*) INTO n FROM "MTC_CA_OPEN_MIX" WHERE "FcCode" = :fc;
            IF :n > 0 THEN
                UPDATE T0 SET T0."MfgAmt" = ROUND(T0."Amount" * X."Mfg" / (X."Mat" + X."Mfg" + X."Lab" + X."Sub"), 2),
                              T0."LabAmt" = ROUND(T0."Amount" * X."Lab" / (X."Mat" + X."Mfg" + X."Lab" + X."Sub"), 2),
                              T0."SubAmt" = ROUND(T0."Amount" * X."Sub" / (X."Mat" + X."Mfg" + X."Lab" + X."Sub"), 2),
                              T0."MatAmt" = T0."Amount" - ROUND(T0."Amount" * X."Mfg" / (X."Mat" + X."Mfg" + X."Lab" + X."Sub"), 2)
                                                        - ROUND(T0."Amount" * X."Lab" / (X."Mat" + X."Mfg" + X."Lab" + X."Sub"), 2)
                                                        - ROUND(T0."Amount" * X."Sub" / (X."Mat" + X."Mfg" + X."Lab" + X."Sub"), 2),
                              T0."Src" = 'PREVMIX'
                  FROM "MTC_CA_S_OPEN" T0
                  JOIN "MTC_CA_OPEN_MIX_ITEM" X ON X."FcCode" = :fc AND X."ItemCode" = T0."ItemCode"
                 WHERE T0."RunId" = :RunId AND ABS(X."Mat" + X."Mfg" + X."Lab" + X."Sub") >= 0.005;
                nMixI := ::ROWCOUNT;
                -- 订单 × 材料：累计领料、累计结转各按自己的比例（SET 右边取更新前的值）
                UPDATE T0 SET T0."CumIssueMfg" = ROUND((T0."CumIssueMat" + T0."CumIssueMfg" + T0."CumIssueLab" + T0."CumIssueSub") * X."IssMfg" / (X."IssMat" + X."IssMfg" + X."IssLab" + X."IssSub"), 2),
                              T0."CumIssueLab" = ROUND((T0."CumIssueMat" + T0."CumIssueMfg" + T0."CumIssueLab" + T0."CumIssueSub") * X."IssLab" / (X."IssMat" + X."IssMfg" + X."IssLab" + X."IssSub"), 2),
                              T0."CumIssueSub" = ROUND((T0."CumIssueMat" + T0."CumIssueMfg" + T0."CumIssueLab" + T0."CumIssueSub") * X."IssSub" / (X."IssMat" + X."IssMfg" + X."IssLab" + X."IssSub"), 2),
                              T0."CumIssueMat" = (T0."CumIssueMat" + T0."CumIssueMfg" + T0."CumIssueLab" + T0."CumIssueSub")
                                               - ROUND((T0."CumIssueMat" + T0."CumIssueMfg" + T0."CumIssueLab" + T0."CumIssueSub") * X."IssMfg" / (X."IssMat" + X."IssMfg" + X."IssLab" + X."IssSub"), 2)
                                               - ROUND((T0."CumIssueMat" + T0."CumIssueMfg" + T0."CumIssueLab" + T0."CumIssueSub") * X."IssLab" / (X."IssMat" + X."IssMfg" + X."IssLab" + X."IssSub"), 2)
                                               - ROUND((T0."CumIssueMat" + T0."CumIssueMfg" + T0."CumIssueLab" + T0."CumIssueSub") * X."IssSub" / (X."IssMat" + X."IssMfg" + X."IssLab" + X."IssSub"), 2),
                              T0."Src" = 'PREVMIX'
                  FROM "MTC_CA_S_ORDER_OPEN" T0
                  JOIN "MTC_CA_OPEN_MIX_OM" X ON X."FcCode" = :fc AND X."OrderType" = T0."OrderType" AND X."OrderEntry" = T0."OrderEntry" AND X."ItemCode" = T0."ItemCode"
                 WHERE T0."RunId" = :RunId AND ABS(X."IssMat" + X."IssMfg" + X."IssLab" + X."IssSub") >= 0.005;
                nMixO := ::ROWCOUNT;
                UPDATE T0 SET T0."CumCarriedMfg" = ROUND((T0."CumCarriedMat" + T0."CumCarriedMfg" + T0."CumCarriedLab" + T0."CumCarriedSub") * X."CarMfg" / (X."CarMat" + X."CarMfg" + X."CarLab" + X."CarSub"), 2),
                              T0."CumCarriedLab" = ROUND((T0."CumCarriedMat" + T0."CumCarriedMfg" + T0."CumCarriedLab" + T0."CumCarriedSub") * X."CarLab" / (X."CarMat" + X."CarMfg" + X."CarLab" + X."CarSub"), 2),
                              T0."CumCarriedSub" = ROUND((T0."CumCarriedMat" + T0."CumCarriedMfg" + T0."CumCarriedLab" + T0."CumCarriedSub") * X."CarSub" / (X."CarMat" + X."CarMfg" + X."CarLab" + X."CarSub"), 2),
                              T0."CumCarriedMat" = (T0."CumCarriedMat" + T0."CumCarriedMfg" + T0."CumCarriedLab" + T0."CumCarriedSub")
                                                 - ROUND((T0."CumCarriedMat" + T0."CumCarriedMfg" + T0."CumCarriedLab" + T0."CumCarriedSub") * X."CarMfg" / (X."CarMat" + X."CarMfg" + X."CarLab" + X."CarSub"), 2)
                                                 - ROUND((T0."CumCarriedMat" + T0."CumCarriedMfg" + T0."CumCarriedLab" + T0."CumCarriedSub") * X."CarLab" / (X."CarMat" + X."CarMfg" + X."CarLab" + X."CarSub"), 2)
                                                 - ROUND((T0."CumCarriedMat" + T0."CumCarriedMfg" + T0."CumCarriedLab" + T0."CumCarriedSub") * X."CarSub" / (X."CarMat" + X."CarMfg" + X."CarLab" + X."CarSub"), 2),
                              T0."Src" = 'PREVMIX'
                  FROM "MTC_CA_S_ORDER_OPEN" T0
                  JOIN "MTC_CA_OPEN_MIX_OM" X ON X."FcCode" = :fc AND X."OrderType" = T0."OrderType" AND X."OrderEntry" = T0."OrderEntry" AND X."ItemCode" = T0."ItemCode"
                 WHERE T0."RunId" = :RunId AND ABS(X."CarMat" + X."CarMfg" + X."CarLab" + X."CarSub") >= 0.005;
                SELECT MAX("SrcRunId") INTO mixRun FROM "MTC_CA_OPEN_MIX" WHERE "FcCode" = :fc;
                Msg := :Msg || '；构成按模拟运行 #' || :mixRun || ' 修正（物料 ' || :nMixI || ' 个，订单 × 材料累计领料 ' || :nMixO || ' 行）';
            END IF;
        END IF;
    END IF;
END
@@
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
@@
CREATE OR REPLACE PROCEDURE "MTC_CA_P_LEGACY_LOAD1" (IN FcCode NVARCHAR(10), IN UserCode NVARCHAR(50), OUT oCode INT, OUT oMsg NVARCHAR(2000))
LANGUAGE SQLSCRIPT AS
BEGIN
    DECLARE d0 DATE; DECLARE d1 DATE;
    DECLARE boot NVARCHAR(10); DECLARE prevFc NVARCHAR(10);
    DECLARE rid BIGINT; DECLARE prevRid BIGINT;
    DECLARE n0301 BIGINT; DECLARE nLine BIGINT; DECLARE nItem BIGINT; DECLARE nOrd BIGINT; DECLARE nMat BIGINT; DECLARE nJdt BIGINT;
    DECLARE nTail BIGINT; DECLARE nCln BIGINT; DECLARE nDup BIGINT;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        oCode := -1;
        oMsg := :FcCode || ' 回填出错：' || ::SQL_ERROR_MESSAGE;
        IF :rid IS NOT NULL THEN
            UPDATE "MTC_CA_RUN" SET "Status" = 'FAIL', "EndTime" = CURRENT_TIMESTAMP, "Msg" = LEFT(:oMsg, 2000) WHERE "RunId" = :rid;
            COMMIT;
        END IF;
    END;
    oCode := -1;
    SELECT MAX(TO_DATE("F_RefDate")), MAX(TO_DATE("T_RefDate")) INTO d0, d1 FROM "OFPR" WHERE "Code" = :FcCode;
    IF :d1 IS NULL THEN
        oMsg := '账期不存在：' || IFNULL(:FcCode, '');
        RETURN;
    END IF;
    boot := "MTC_CA_F_PARAM"('BOOTSTRAP_FC', :FcCode);
    IF :boot IS NULL OR :FcCode > :boot THEN
        oMsg := :FcCode || ' 在承接账期 BOOTSTRAP_FC（' || IFNULL(:boot, '没有配置') || '）以后，由新框架计算，不回填';
        RETURN;
    END IF;
    SELECT COUNT(*) INTO n0301 FROM "MTC_COST_0301_INVNT" WHERE "FcCode" = :FcCode AND "CostCode" = '20';
    IF :n0301 = 0 THEN
        oMsg := :FcCode || ' 旧框架没有结果（MTC_COST_0301_INVNT 没有这一期），先在旧框架算完这一期';
        RETURN;
    END IF;
    SELECT MAX("Code") INTO prevFc FROM "OFPR" WHERE "Code" < :FcCode;
    SELECT MAX("RunId") INTO prevRid FROM "MTC_CA_RUN"
     WHERE "FcCode" = :prevFc AND "RunType" = 'H' AND "Scenario" = 'LEGACY' AND "Status" = 'OK';

    SELECT "MTC_CA_SEQ_RUN".NEXTVAL INTO rid FROM DUMMY;
    -- 运行头单独提交：出错回滚时运行记录仍在（同 MTC_CA_P_RUN_START）
    BEGIN AUTONOMOUS TRANSACTION
        INSERT INTO "MTC_CA_RUN" ("RunId", "FcCode", "RunType", "Scenario", "Initiator", "UserCode", "StartTime", "Status", "Converged", "Msg")
        VALUES (:rid, :FcCode, 'H', 'LEGACY', 'USER', :UserCode, CURRENT_TIMESTAMP, 'RUNNING', 'Y', '旧框架历史回填');
    END;

    -- 料工费比例（与期初承接同一算法）
    CALL "MTC_CA_P_LEGACY_RATIO"(:FcCode, rat);

    -- ---------------- 单据行：0302（CostCode 20） ----------------
    src = SELECT D."ID", IFNULL(D."ObjType", '') AS "ObjType", IFNULL(D."DocEntry", 0) AS "DocEntry", D."DocNum", D."LineNum",
                 IFNULL(D."DocDate", :d1) AS "DocDate", D."TransCode", D."BaseType", D."BaseEntry", D."BaseLine", D."ItemCode", D."WhsCode",
                 IFNULL(D."Quantity", 0) AS "Qty", IFNULL(D."Amount", 0) AS "Amt", D."Price", D."BusiType", D."OcrCode1",
                 COALESCE(NULLIF(D."AcctCode", ''), NULLIF(D."AcctCOde", '')) AS "Acct", D."IsUpdatePrice"
            FROM "MTC_COST_0302_INVNTDETAIL1" D
           WHERE D."FcCode" = :FcCode AND D."CostCode" = '20' AND D."ItemCode" IS NOT NULL;
    ln = SELECT ROW_NUMBER() OVER (ORDER BY S."DocDate", S."ObjType", S."DocEntry", S."LineNum", S."ID") AS "LineId", S.*,
                CASE WHEN S."ObjType" IN ('59', '60') AND S."BaseType" IN ('202', 'MTC_OWOR') AND S."BaseEntry" IS NOT NULL THEN S."BaseType" END AS "OT",
                IFNULL(R."RMfg", 0) AS "rF", IFNULL(R."RLab", 0) AS "rL", IFNULL(R."RSub", 0) AS "rS"
           FROM :src S
           LEFT JOIN :rat R ON R."ItemCode" = S."ItemCode";

    INSERT INTO "MTC_CA_S_LINE" ("FcCode", "RunType", "Scenario", "RunId", "LineId", "Src", "SrcKey", "ObjType", "DocEntry", "DocNum", "LineNum",
                                 "Canceled", "DocDate", "ItemCode", "WhsCode", "Qty", "TransCode", "Dir", "BusiType", "BusiClass",
                                 "BaseType", "BaseEntry", "BaseLine", "OrderType", "OrderEntry", "OrderLine", "AcctCode", "OcrCode", "SharedExp", "NoCost")
    SELECT :FcCode, 'H', 'LEGACY', :rid, L."LineId", 'LEGACY', IFNULL(TO_NVARCHAR(L."ID"), 'L' || TO_NVARCHAR(L."LineId")),
           LEFT(L."ObjType", 20), L."DocEntry", TO_NVARCHAR(L."DocNum"), L."LineNum", 'N', L."DocDate", LEFT(L."ItemCode", 50), LEFT(L."WhsCode", 8), L."Qty",
           LEFT(L."TransCode", 10), T."U_IOType", LEFT(L."BusiType", 20), C."U_TransType",
           LEFT(L."BaseType", 20), TO_NVARCHAR(L."BaseEntry"), TO_NVARCHAR(L."BaseLine"),
           L."OT", CASE WHEN L."OT" IS NOT NULL THEN L."BaseEntry" END, CASE WHEN L."OT" IS NOT NULL THEN L."BaseLine" END,
           LEFT(L."Acct", 15), LEFT(L."OcrCode1", 20), 'N', 'N'
      FROM :ln L
      LEFT JOIN "@MTC_COST_IOTYPE" T ON T."Code" = L."TransCode"
      LEFT JOIN "@U_CIOTRN" C ON C."Code" = L."BusiType" AND L."ObjType" IN ('59', '60');
    nLine := ::ROWCOUNT;

    -- 金额按物料比例拆四项：制造、人工、委外四舍五入到分，材料 = 金额 − 其余三项（合计不变，同期初承接）
    INSERT INTO "MTC_CA_R_LINE" ("FcCode", "RunType", "Scenario", "RunId", "LineId", "ItemCode", "TransCode", "Qty", "Cat", "InVal",
                                 "OrderType", "OrderEntry", "IsShared", "MatAmt", "MfgAmt", "LabAmt", "SubAmt", "Amount", "Price", "PriceSrc", "RuleId", "Iter")
    SELECT :FcCode, 'H', 'LEGACY', :rid, L."LineId", LEFT(L."ItemCode", 50), LEFT(L."TransCode", 10), L."Qty", 'LEGACY', 'N',
           L."OT", CASE WHEN L."OT" IS NOT NULL THEN L."BaseEntry" END, 'N',
           L."Amt" - ROUND(L."Amt" * L."rF", 2) - ROUND(L."Amt" * L."rL", 2) - ROUND(L."Amt" * L."rS", 2),
           ROUND(L."Amt" * L."rF", 2), ROUND(L."Amt" * L."rL", 2), ROUND(L."Amt" * L."rS", 2), L."Amt",
           L."Price", LEFT('旧 0302' || CASE WHEN IFNULL(L."IsUpdatePrice", '') <> '' THEN ' ' || L."IsUpdatePrice" ELSE '' END, 200), 'LEGACY', 0
      FROM :ln L;

    -- ---------------- 物料：R_ITEM、S_ITEM ----------------
    inv = SELECT I."ItemCode", SUM(IFNULL(I."QC_Qty", 0)) AS "QCQ", SUM(IFNULL(I."QC_Amount", 0)) AS "QCA",
                 SUM(IFNULL(I."QM_Qty", 0)) AS "QMQ", SUM(IFNULL(I."QM_Amount", 0)) AS "QMA", MAX(I."iLevel") AS "Lv"
            FROM "MTC_COST_0301_INVNT" I
           WHERE I."FcCode" = :FcCode AND I."CostCode" = '20'
           GROUP BY I."ItemCode";
    -- 期初：有上期 H 运行取它的期末；没有（回填的第一期）取 0301 期初按本期比例拆
    op = SELECT "ItemCode", CAST("EndQty" AS DECIMAL(19,6)) AS "Q", CAST("EndMat" AS DECIMAL(19,6)) AS "M", CAST("EndMfg" AS DECIMAL(19,6)) AS "F",
                CAST("EndLab" AS DECIMAL(19,6)) AS "L", CAST("EndSub" AS DECIMAL(19,6)) AS "S"
           FROM "MTC_CA_R_ITEM" WHERE "RunId" = :prevRid
         UNION ALL
         SELECT I."ItemCode", CAST(I."QCQ" AS DECIMAL(19,6)),
                CAST(I."QCA" - ROUND(I."QCA" * IFNULL(R."RMfg", 0), 2) - ROUND(I."QCA" * IFNULL(R."RLab", 0), 2) - ROUND(I."QCA" * IFNULL(R."RSub", 0), 2) AS DECIMAL(19,6)),
                CAST(ROUND(I."QCA" * IFNULL(R."RMfg", 0), 2) AS DECIMAL(19,6)), CAST(ROUND(I."QCA" * IFNULL(R."RLab", 0), 2) AS DECIMAL(19,6)),
                CAST(ROUND(I."QCA" * IFNULL(R."RSub", 0), 2) AS DECIMAL(19,6))
           FROM :inv I LEFT JOIN :rat R ON R."ItemCode" = I."ItemCode"
          WHERE :prevRid IS NULL;
    -- 入库 = 数量为正（数量为 0 的发票差额、重估按交易类型方向）的行，同 R03 口径
    lin = SELECT L."ItemCode",
                 SUM(CASE WHEN L."Qty" > 0 OR (L."Qty" = 0 AND IFNULL(S."Dir", 'I') = 'I') THEN L."Qty" ELSE 0 END) AS "IQ",
                 SUM(CASE WHEN L."Qty" > 0 OR (L."Qty" = 0 AND IFNULL(S."Dir", 'I') = 'I') THEN L."MatAmt" ELSE 0 END) AS "IM",
                 SUM(CASE WHEN L."Qty" > 0 OR (L."Qty" = 0 AND IFNULL(S."Dir", 'I') = 'I') THEN L."MfgAmt" ELSE 0 END) AS "IFg",
                 SUM(CASE WHEN L."Qty" > 0 OR (L."Qty" = 0 AND IFNULL(S."Dir", 'I') = 'I') THEN L."LabAmt" ELSE 0 END) AS "IL",
                 SUM(CASE WHEN L."Qty" > 0 OR (L."Qty" = 0 AND IFNULL(S."Dir", 'I') = 'I') THEN L."SubAmt" ELSE 0 END) AS "ISb",
                 SUM(L."Amount") AS "Net"
            FROM "MTC_CA_R_LINE" L JOIN "MTC_CA_S_LINE" S ON S."RunId" = L."RunId" AND S."LineId" = L."LineId"
           WHERE L."RunId" = :rid
           GROUP BY L."ItemCode";
    ikey = SELECT "ItemCode" FROM :inv WHERE "QCQ" <> 0 OR "QCA" <> 0 OR "QMQ" <> 0 OR "QMA" <> 0
           UNION SELECT "ItemCode" FROM :op WHERE "Q" <> 0 OR "M" <> 0 OR "F" <> 0 OR "L" <> 0 OR "S" <> 0
           UNION SELECT "ItemCode" FROM :lin;
    it = SELECT K."ItemCode",
                COALESCE(V."iLevel", I."Lv", -1) AS "Lv",
                IFNULL(O."Q", 0) AS "OQ", IFNULL(O."M", 0) AS "OM", IFNULL(O."F", 0) AS "OFg", IFNULL(O."L", 0) AS "OL", IFNULL(O."S", 0) AS "OS",
                IFNULL(N."IQ", 0) AS "IQ", IFNULL(N."IM", 0) AS "IM", IFNULL(N."IFg", 0) AS "IFg", IFNULL(N."IL", 0) AS "IL", IFNULL(N."ISb", 0) AS "ISb",
                IFNULL(N."Net", 0) AS "Net",
                IFNULL(I."QMQ", 0) AS "EQ",
                IFNULL(I."QMA", 0) - ROUND(IFNULL(I."QMA", 0) * IFNULL(R."RMfg", 0), 2) - ROUND(IFNULL(I."QMA", 0) * IFNULL(R."RLab", 0), 2)
                                   - ROUND(IFNULL(I."QMA", 0) * IFNULL(R."RSub", 0), 2) AS "EM",
                ROUND(IFNULL(I."QMA", 0) * IFNULL(R."RMfg", 0), 2) AS "EF", ROUND(IFNULL(I."QMA", 0) * IFNULL(R."RLab", 0), 2) AS "EL",
                ROUND(IFNULL(I."QMA", 0) * IFNULL(R."RSub", 0), 2) AS "ES",
                IFNULL(I."QMA", 0) AS "EA"
           FROM :ikey K
           LEFT JOIN :inv I ON I."ItemCode" = K."ItemCode"
           LEFT JOIN :op O ON O."ItemCode" = K."ItemCode"
           LEFT JOIN :lin N ON N."ItemCode" = K."ItemCode"
           LEFT JOIN :rat R ON R."ItemCode" = K."ItemCode"
           LEFT JOIN (SELECT "ItemCode", MAX("iLevel") AS "iLevel" FROM "U_COILV" WHERE "FcCode" = :FcCode GROUP BY "ItemCode") V ON V."ItemCode" = K."ItemCode";
    it2 = SELECT T.*, T."EQ" - T."OQ" - T."IQ" AS "XQ",
                 T."EM" - T."OM" - T."IM" AS "XM", T."EF" - T."OFg" - T."IFg" AS "XF", T."EL" - T."OL" - T."IL" AS "XL", T."ES" - T."OS" - T."ISb" AS "XS",
                 T."EA" - (T."OM" + T."OFg" + T."OL" + T."OS") - T."Net" AS "Tail"
            FROM :it T;
    INSERT INTO "MTC_CA_R_ITEM" ("FcCode", "RunType", "Scenario", "RunId", "ItemCode", "iLevel",
        "OpenQty", "OpenMat", "OpenMfg", "OpenLab", "OpenSub", "PMat", "PMfg", "PLab", "PSub", "PriceSrc",
        "InQty", "InMat", "InMfg", "InLab", "InSub", "OutQty", "OutMat", "OutMfg", "OutLab", "OutSub",
        "EndQty", "EndMat", "EndMfg", "EndLab", "EndSub", "EndAmount", "Flags", "TailAmt",
        "RtOpenMat", "RtOpenLab", "RtOpenMfg", "RtOpenSub", "RtInMat", "RtInLab", "RtInMfg", "RtInSub",
        "RtOutMat", "RtOutLab", "RtOutMfg", "RtOutSub", "RtEndMat", "RtEndLab", "RtEndMfg", "RtEndSub")
    SELECT :FcCode, 'H', 'LEGACY', :rid, LEFT(T."ItemCode", 50), T."Lv",
           T."OQ", T."OM", T."OFg", T."OL", T."OS",
           CASE WHEN T."EQ" <> 0 THEN T."EM" / T."EQ" ELSE 0 END, CASE WHEN T."EQ" <> 0 THEN T."EF" / T."EQ" ELSE 0 END,
           CASE WHEN T."EQ" <> 0 THEN T."EL" / T."EQ" ELSE 0 END, CASE WHEN T."EQ" <> 0 THEN T."ES" / T."EQ" ELSE 0 END, 'LEGACY',
           T."IQ", T."IM", T."IFg", T."IL", T."ISb", T."XQ", T."XM", T."XF", T."XL", T."XS",
           T."EQ", T."EM", T."EF", T."EL", T."ES", T."EA",
           CASE WHEN ABS(T."Tail") >= 0.005 THEN '旧框架期末 ≠ 期初 + 收发，差额记尾差' END, T."Tail",
           CASE WHEN T."OM" + T."OFg" + T."OL" + T."OS" <> 0 THEN ROUND(T."OM" / (T."OM" + T."OFg" + T."OL" + T."OS") * 100, 4) END,
           CASE WHEN T."OM" + T."OFg" + T."OL" + T."OS" <> 0 THEN ROUND(T."OL" / (T."OM" + T."OFg" + T."OL" + T."OS") * 100, 4) END,
           CASE WHEN T."OM" + T."OFg" + T."OL" + T."OS" <> 0 THEN ROUND(T."OFg" / (T."OM" + T."OFg" + T."OL" + T."OS") * 100, 4) END,
           CASE WHEN T."OM" + T."OFg" + T."OL" + T."OS" <> 0 THEN ROUND(T."OS" / (T."OM" + T."OFg" + T."OL" + T."OS") * 100, 4) END,
           CASE WHEN T."IM" + T."IFg" + T."IL" + T."ISb" <> 0 THEN ROUND(T."IM" / (T."IM" + T."IFg" + T."IL" + T."ISb") * 100, 4) END,
           CASE WHEN T."IM" + T."IFg" + T."IL" + T."ISb" <> 0 THEN ROUND(T."IL" / (T."IM" + T."IFg" + T."IL" + T."ISb") * 100, 4) END,
           CASE WHEN T."IM" + T."IFg" + T."IL" + T."ISb" <> 0 THEN ROUND(T."IFg" / (T."IM" + T."IFg" + T."IL" + T."ISb") * 100, 4) END,
           CASE WHEN T."IM" + T."IFg" + T."IL" + T."ISb" <> 0 THEN ROUND(T."ISb" / (T."IM" + T."IFg" + T."IL" + T."ISb") * 100, 4) END,
           CASE WHEN T."XM" + T."XF" + T."XL" + T."XS" <> 0 THEN ROUND(T."XM" / (T."XM" + T."XF" + T."XL" + T."XS") * 100, 4) END,
           CASE WHEN T."XM" + T."XF" + T."XL" + T."XS" <> 0 THEN ROUND(T."XL" / (T."XM" + T."XF" + T."XL" + T."XS") * 100, 4) END,
           CASE WHEN T."XM" + T."XF" + T."XL" + T."XS" <> 0 THEN ROUND(T."XF" / (T."XM" + T."XF" + T."XL" + T."XS") * 100, 4) END,
           CASE WHEN T."XM" + T."XF" + T."XL" + T."XS" <> 0 THEN ROUND(T."XS" / (T."XM" + T."XF" + T."XL" + T."XS") * 100, 4) END,
           CASE WHEN T."EA" <> 0 THEN ROUND(T."EM" / T."EA" * 100, 4) END, CASE WHEN T."EA" <> 0 THEN ROUND(T."EL" / T."EA" * 100, 4) END,
           CASE WHEN T."EA" <> 0 THEN ROUND(T."EF" / T."EA" * 100, 4) END, CASE WHEN T."EA" <> 0 THEN ROUND(T."ES" / T."EA" * 100, 4) END
      FROM :it2 T;
    nItem := ::ROWCOUNT;
    SELECT COUNT(*) INTO nTail FROM "MTC_CA_R_ITEM" WHERE "RunId" = :rid AND ABS("TailAmt") >= 0.005;

    INSERT INTO "MTC_CA_S_ITEM" ("FcCode", "RunType", "Scenario", "RunId", "ItemCode", "ItemName", "ItmsGrpCod", "GrpType",
                                 "CalType", "InvntItem", "IsBomFather", "iLevel", "LevelSrc", "LevelNote")
    SELECT :FcCode, 'H', 'LEGACY', :rid, R."ItemCode", M."ItemName", TO_NVARCHAR(M."ItmsGrpCod"), G."U_ItemGrpType",
           M."U_ItemProp", M."InvntItem",
           CASE WHEN EXISTS (SELECT 1 FROM "OITT" B WHERE B."Code" = R."ItemCode") THEN 'Y' ELSE 'N' END,
           R."iLevel", 'LEGACY', '旧框架 U_COILV 该期层级'
      FROM "MTC_CA_R_ITEM" R
      LEFT JOIN "OITM" M ON M."ItemCode" = R."ItemCode"
      LEFT JOIN "OITB" G ON G."ItmsGrpCod" = M."ItmsGrpCod"
     WHERE R."RunId" = :rid;

    -- ---------------- 订单 ----------------
    -- 本期完工成本（旧 0402 写的 0321_OWOR_SUM；完工材料 = Amount − 制造 − 人工 − 委外，使四项合计 = 旧 Amount）
    osum0 = SELECT IFNULL("DocType", '202') AS "OT", TO_INTEGER("WorEntry") AS "OE", MAX("WorType") AS "WT", MAX("ItemCode") AS "Item",
                  MAX("iLevel") AS "Lv", SUM(IFNULL("IgnQty", 0)) AS "Rq", SUM(IFNULL("Amount", 0)) AS "A",
                  SUM(IFNULL("3LabAmount", 0)) AS "F", SUM(IFNULL("2ManExp", 0)) AS "L", SUM(IFNULL("4WWExp", 0)) AS "S"   -- 3LabAmount = 制造、2ManExp = 人工（字段名与内容相反，用户 2026-11-23）
             FROM "MTC_COST_0321_OWOR_SUM"
            WHERE "FcCode" = :FcCode AND TO_NVARCHAR("WorEntry") LIKE_REGEXPR '^[0-9]+$'
            GROUP BY IFNULL("DocType", '202'), TO_INTEGER("WorEntry")
           HAVING SUM(ABS(IFNULL("IgnQty", 0))) + SUM(ABS(IFNULL("Amount", 0))) + SUM(ABS(IFNULL("2ManExp", 0)))
                  + SUM(ABS(IFNULL("3LabAmount", 0))) + SUM(ABS(IFNULL("4WWExp", 0))) <> 0;
    -- 旧框架缺陷 #28（用户 2026-11-23 选定：回填时剔除）：0401 第 3–5 级只按 WorEntry 汇总费用，同号的另一类订单（202 / MTC_OWOR）
    -- 在 0321_OWOR2 的制造、人工被重复计入。本期没有完工（IgnQty = 0）的订单，这笔费用没有入库、不影响库存，
    -- 回填时制造 / 人工改回订单自己在 0321_OWOR2 的分摊额（按 DocType + WorEntry），完工成本同额减少；
    -- 有完工的订单重复费用已进了入库成本，照原样保留（已知差异，C17 可查）。委外加工费、材料不动。核对 L02 按同一规则扣除。
    own = SELECT IFNULL("DocType", '202') AS "OT", TO_INTEGER("WorEntry") AS "OE",
                 -SUM(CASE WHEN "CostCode" = '30' THEN IFNULL("Amount", 0) ELSE 0 END) AS "F",
                 -SUM(CASE WHEN "CostCode" = '40' THEN IFNULL("Amount", 0) ELSE 0 END) AS "L"
            FROM "MTC_COST_0321_OWOR2"
           WHERE "FcCode" = :FcCode AND TO_NVARCHAR("WorEntry") LIKE_REGEXPR '^[0-9]+$'
           GROUP BY IFNULL("DocType", '202'), TO_INTEGER("WorEntry");
    dup = SELECT S."OT", S."OE", S."F" - IFNULL(W."F", 0) AS "DF", S."L" - IFNULL(W."L", 0) AS "DL"
            FROM :osum0 S
            LEFT JOIN :own W ON W."OT" = S."OT" AND W."OE" = S."OE"
           WHERE S."Rq" = 0
             AND (ABS(S."F" - IFNULL(W."F", 0)) >= 0.01 OR ABS(S."L" - IFNULL(W."L", 0)) >= 0.01)
             AND EXISTS (SELECT 1 FROM :own X WHERE X."OE" = S."OE" AND X."OT" <> S."OT");
    SELECT COUNT(*) INTO nDup FROM :dup;
    osum = SELECT S."OT", S."OE", S."WT", S."Item", S."Lv", S."Rq",
                  S."A" - IFNULL(D."DF", 0) - IFNULL(D."DL", 0) AS "A",
                  S."F" - IFNULL(D."DF", 0) AS "F", S."L" - IFNULL(D."DL", 0) AS "L", S."S"
             FROM :osum0 S
             LEFT JOIN :dup D ON D."OT" = S."OT" AND D."OE" = S."OE"
            WHERE S."Rq" <> 0 OR ABS(S."A" - IFNULL(D."DF", 0) - IFNULL(D."DL", 0)) >= 0.005 OR ABS(S."F" - IFNULL(D."DF", 0)) >= 0.005
               OR ABS(S."L" - IFNULL(D."DL", 0)) >= 0.005 OR S."S" <> 0;
    -- 本期领料（0321_OWOR1 出库为负，取反为正；生产退料为负）
    iss = SELECT IFNULL("DocType", '202') AS "OT", TO_INTEGER("WorEntry") AS "OE", "ItemCode",
                 -SUM(IFNULL("IgeQty", 0)) AS "Q", -SUM(IFNULL("Amount", 0)) AS "A"
            FROM "MTC_COST_0321_OWOR1"
           WHERE "FcCode" = :FcCode AND TO_NVARCHAR("WorEntry") LIKE_REGEXPR '^[0-9]+$' AND "ItemCode" IS NOT NULL
           GROUP BY IFNULL("DocType", '202'), TO_INTEGER("WorEntry"), "ItemCode"
          HAVING SUM(IFNULL("IgeQty", 0)) <> 0 OR SUM(IFNULL("Amount", 0)) <> 0;
    -- 各材料本期完工结转（旧 0402 写的 0321_OWOR1_REG），只用来分摊完工材料
    reg = SELECT IFNULL("DocType", '202') AS "OT", TO_INTEGER("WorEntry") AS "OE", "ItemCode", SUM(IFNULL("Amount", 0)) AS "W"
            FROM "MTC_COST_0321_OWOR1_REG"
           WHERE "FcCode" = :FcCode AND TO_NVARCHAR("WorEntry") LIKE_REGEXPR '^[0-9]+$' AND "ItemCode" IS NOT NULL
           GROUP BY IFNULL("DocType", '202'), TO_INTEGER("WorEntry"), "ItemCode"
          HAVING SUM(IFNULL("Amount", 0)) <> 0;
    -- 期初（订单 × 材料）：有上期 H 运行取它（同 P20_OPEN：累计领料 = 期初 + 领料，累计结转 = 期初 + 结转 + 关单差异，上期按关单处理的订单不带入）；
    -- 没有（回填的第一期）取 0321_OWOR1 截至上期累计领料、上期 0322_OWOR_ZCP1 在产品，累计结转 = 累计领料 − 在产品，按材料比例拆四项
    cum = SELECT IFNULL("DocType", '202') AS "OT", TO_INTEGER("WorEntry") AS "OE", "ItemCode",
                 -SUM(IFNULL("IgeQty", 0)) AS "Q", -SUM(IFNULL("Amount", 0)) AS "A"
            FROM "MTC_COST_0321_OWOR1"
           WHERE "FcCode" < :FcCode AND TO_NVARCHAR("WorEntry") LIKE_REGEXPR '^[0-9]+$' AND "ItemCode" IS NOT NULL AND :prevRid IS NULL
           GROUP BY IFNULL("DocType", '202'), TO_INTEGER("WorEntry"), "ItemCode";
    zp = SELECT IFNULL("DocType", '202') AS "OT", "WorEntry" AS "OE", "ItemCode", SUM(IFNULL("Amount", 0)) AS "A"
           FROM "MTC_COST_0322_OWOR_ZCP1"
          WHERE "FcCode" = :prevFc AND "ItemCode" IS NOT NULL AND :prevRid IS NULL
          GROUP BY IFNULL("DocType", '202'), "WorEntry", "ItemCode";
    old0 = SELECT IFNULL(C."OT", Z."OT") AS "OT", IFNULL(C."OE", Z."OE") AS "OE", IFNULL(C."ItemCode", Z."ItemCode") AS "ItemCode",
                  IFNULL(C."Q", 0) AS "Q", IFNULL(C."A", 0) AS "IA", IFNULL(C."A", 0) - IFNULL(Z."A", 0) AS "CA"
             FROM :cum C FULL JOIN :zp Z ON Z."OT" = C."OT" AND Z."OE" = C."OE" AND Z."ItemCode" = C."ItemCode";
    opn = SELECT M."OrderType" AS "OT", M."OrderEntry" AS "OE", M."ItemCode",
                 CAST(M."OpenIssQty" + M."IssQty" AS DECIMAL(19,6)) AS "Q",
                 CAST(M."OpenIssMat" + M."IssMat" AS DECIMAL(19,6)) AS "IM", CAST(M."OpenIssMfg" + M."IssMfg" AS DECIMAL(19,6)) AS "IFg",
                 CAST(M."OpenIssLab" + M."IssLab" AS DECIMAL(19,6)) AS "IL", CAST(M."OpenIssSub" + M."IssSub" AS DECIMAL(19,6)) AS "ISb",
                 CAST(M."OpenCarMat" + M."CarMat" + M."ClsMat" AS DECIMAL(19,6)) AS "CM", CAST(M."OpenCarMfg" + M."CarMfg" + M."ClsMfg" AS DECIMAL(19,6)) AS "CF",
                 CAST(M."OpenCarLab" + M."CarLab" + M."ClsLab" AS DECIMAL(19,6)) AS "CL", CAST(M."OpenCarSub" + M."CarSub" + M."ClsSub" AS DECIMAL(19,6)) AS "CS"
            FROM "MTC_CA_R_ORDER_MAT" M
            JOIN "MTC_CA_R_ORDER" O ON O."RunId" = M."RunId" AND O."OrderType" = M."OrderType" AND O."OrderEntry" = M."OrderEntry"
           WHERE M."RunId" = :prevRid AND O."ClosedInFc" = 'N'
          UNION ALL
          SELECT X."OT", X."OE", X."ItemCode", CAST(X."Q" AS DECIMAL(19,6)),
                 CAST(X."IA" - ROUND(X."IA" * IFNULL(R."RMfg", 0), 2) - ROUND(X."IA" * IFNULL(R."RLab", 0), 2) - ROUND(X."IA" * IFNULL(R."RSub", 0), 2) AS DECIMAL(19,6)),
                 CAST(ROUND(X."IA" * IFNULL(R."RMfg", 0), 2) AS DECIMAL(19,6)), CAST(ROUND(X."IA" * IFNULL(R."RLab", 0), 2) AS DECIMAL(19,6)),
                 CAST(ROUND(X."IA" * IFNULL(R."RSub", 0), 2) AS DECIMAL(19,6)),
                 CAST(X."CA" - ROUND(X."CA" * IFNULL(R."RMfg", 0), 2) - ROUND(X."CA" * IFNULL(R."RLab", 0), 2) - ROUND(X."CA" * IFNULL(R."RSub", 0), 2) AS DECIMAL(19,6)),
                 CAST(ROUND(X."CA" * IFNULL(R."RMfg", 0), 2) AS DECIMAL(19,6)), CAST(ROUND(X."CA" * IFNULL(R."RLab", 0), 2) AS DECIMAL(19,6)),
                 CAST(ROUND(X."CA" * IFNULL(R."RSub", 0), 2) AS DECIMAL(19,6))
            FROM :old0 X LEFT JOIN :rat R ON R."ItemCode" = X."ItemCode"
           WHERE :prevRid IS NULL
             AND (ABS(X."IA" - X."CA") >= 0.005
                  OR EXISTS (SELECT 1 FROM :osum S WHERE S."OT" = X."OT" AND S."OE" = X."OE")
                  OR EXISTS (SELECT 1 FROM :iss S WHERE S."OT" = X."OT" AND S."OE" = X."OE"));

    -- 订单范围：本期有完工成本、领料、期初在产品的订单
    okey = SELECT "OT", "OE" FROM :osum UNION SELECT "OT", "OE" FROM :iss UNION SELECT "OT", "OE" FROM :opn UNION SELECT "OT", "OE" FROM :reg;
    ord = SELECT '202' AS "OT", W."DocEntry" AS "OE", TO_NVARCHAR(W."DocNum") AS "Num", TO_NVARCHAR(W."U_OrdType") AS "WT", W."ItemCode",
                 W."PlannedQty", TO_DATE(W."PostDate") AS "PostDate", TO_NVARCHAR(W."Status") AS "St", TO_DATE(W."CloseDate") AS "CloseDate", W."CardCode"
            FROM "OWOR" W
          UNION ALL
          SELECT 'MTC_OWOR', M."DocEntry", TO_NVARCHAR(M."DocNum"), TO_NVARCHAR(M."U_OrdType"), M."U_ItemCode", M."U_PlannedQty",
                 TO_DATE(M."U_PostDate"), TO_NVARCHAR(M."U_Status"), TO_DATE(M."U_CloseDate"), M."U_CardCode"
            FROM "@MTC_OWOR" M;
    -- 截至上期累计入库：0321_OWOR 以前各期合计（上期没有动静的订单不在上期 H 运行里，所以不从它取）
    prq = SELECT IFNULL("DocType", '202') AS "OT", TO_INTEGER("WorEntry") AS "OE", SUM(IFNULL("IgnQty", 0)) AS "Q"
            FROM "MTC_COST_0321_OWOR"
           WHERE "FcCode" < :FcCode AND TO_NVARCHAR("WorEntry") LIKE_REGEXPR '^[0-9]+$'
           GROUP BY IFNULL("DocType", '202'), TO_INTEGER("WorEntry");
    INSERT INTO "MTC_CA_S_ORDER" ("FcCode", "RunType", "Scenario", "RunId", "OrderType", "OrderEntry", "OrderNum", "WorType",
        "ItemCode", "PlannedQty", "PostDate", "B1Status", "CloseDate", "StatusAtEnd", "ClosedInFc", "InScope", "CardCode", "RecvQty", "PrevRecvQty")
    SELECT :FcCode, 'H', 'LEGACY', :rid, K."OT", K."OE", O."Num", COALESCE(O."WT", S."WT"), COALESCE(O."ItemCode", S."Item"), O."PlannedQty",
           O."PostDate", O."St", O."CloseDate",
           CASE WHEN O."St" = 'L' AND (O."CloseDate" IS NULL OR O."CloseDate" <= :d1) THEN 'CLOSED' ELSE 'OPEN' END,
           CASE WHEN O."St" = 'L' AND O."CloseDate" BETWEEN :d0 AND :d1 THEN 'Y' ELSE 'N' END,
           'Y', O."CardCode", IFNULL(S."Rq", 0), IFNULL(P."Q", 0)
      FROM :okey K
      LEFT JOIN :ord O ON O."OT" = K."OT" AND O."OE" = K."OE"
      LEFT JOIN :osum S ON S."OT" = K."OT" AND S."OE" = K."OE"
      LEFT JOIN :prq P ON P."OT" = K."OT" AND P."OE" = K."OE";
    nOrd := ::ROWCOUNT;

    INSERT INTO "MTC_CA_S_ORDER_LINE" ("FcCode", "RunType", "Scenario", "RunId", "OrderType", "OrderEntry", "OrderLine",
                                       "ItemCode", "BaseQty", "PlannedQty")
    SELECT :FcCode, 'H', 'LEGACY', :rid, '202', L."DocEntry", L."LineNum", L."ItemCode", L."BaseQty", L."PlannedQty"
      FROM "WOR1" L
      JOIN "MTC_CA_S_ORDER" O ON O."RunId" = :rid AND O."OrderType" = '202' AND O."OrderEntry" = L."DocEntry"
     WHERE L."ItemType" = 4
    UNION ALL
    SELECT :FcCode, 'H', 'LEGACY', :rid, 'MTC_OWOR', L."DocEntry", L."LineId", L."U_ItemCode", L."U_BaseQty", L."U_PlannedQty"
      FROM "@MTC_WOR1" L
      JOIN "MTC_CA_S_ORDER" O ON O."RunId" = :rid AND O."OrderType" = 'MTC_OWOR' AND O."OrderEntry" = L."DocEntry";

    -- 订单 × 材料：期初 + 本期领料（按材料比例拆四项）+ 委外加工费行 '#SUBFEE'；完工材料没有任何材料行可分的订单补一行 '#LEGACY'
    mk = SELECT "OT", "OE", "ItemCode" FROM :opn
         UNION SELECT "OT", "OE", "ItemCode" FROM :iss
         UNION SELECT "OT", "OE", "ItemCode" FROM :reg
         UNION SELECT "OT", "OE", '#SUBFEE' FROM :osum WHERE "S" <> 0
         UNION SELECT S."OT", S."OE", '#LEGACY' FROM :osum S
                WHERE S."A" - S."F" - S."L" - S."S" <> 0
                  AND NOT EXISTS (SELECT 1 FROM :opn X WHERE X."OT" = S."OT" AND X."OE" = S."OE" AND X."ItemCode" <> '#SUBFEE')
                  AND NOT EXISTS (SELECT 1 FROM :iss X WHERE X."OT" = S."OT" AND X."OE" = S."OE")
                  AND NOT EXISTS (SELECT 1 FROM :reg X WHERE X."OT" = S."OT" AND X."OE" = S."OE");
    m1 = SELECT K."OT", K."OE", K."ItemCode",
                IFNULL(P."Q", 0) AS "PQ", IFNULL(P."IM", 0) AS "PIM", IFNULL(P."IFg", 0) AS "PIF", IFNULL(P."IL", 0) AS "PIL", IFNULL(P."ISb", 0) AS "PIS",
                IFNULL(P."CM", 0) AS "PCM", IFNULL(P."CF", 0) AS "PCF", IFNULL(P."CL", 0) AS "PCL", IFNULL(P."CS", 0) AS "PCS",
                IFNULL(I."Q", 0) AS "NQ",
                CASE WHEN K."ItemCode" = '#SUBFEE' THEN 0
                     ELSE IFNULL(I."A", 0) - ROUND(IFNULL(I."A", 0) * IFNULL(R."RMfg", 0), 2) - ROUND(IFNULL(I."A", 0) * IFNULL(R."RLab", 0), 2)
                          - ROUND(IFNULL(I."A", 0) * IFNULL(R."RSub", 0), 2) END AS "NM",
                CASE WHEN K."ItemCode" = '#SUBFEE' THEN 0 ELSE ROUND(IFNULL(I."A", 0) * IFNULL(R."RMfg", 0), 2) END AS "NF",
                CASE WHEN K."ItemCode" = '#SUBFEE' THEN 0 ELSE ROUND(IFNULL(I."A", 0) * IFNULL(R."RLab", 0), 2) END AS "NL",
                CASE WHEN K."ItemCode" = '#SUBFEE' THEN IFNULL(S."S", 0) ELSE ROUND(IFNULL(I."A", 0) * IFNULL(R."RSub", 0), 2) END AS "NS",
                IFNULL(G."W", 0) AS "W",
                IFNULL(R."RMat", 1) AS "rM", IFNULL(R."RMfg", 0) AS "rF", IFNULL(R."RLab", 0) AS "rL", IFNULL(R."RSub", 0) AS "rS"
           FROM :mk K
           LEFT JOIN :opn P ON P."OT" = K."OT" AND P."OE" = K."OE" AND P."ItemCode" = K."ItemCode"
           LEFT JOIN :iss I ON I."OT" = K."OT" AND I."OE" = K."OE" AND I."ItemCode" = K."ItemCode"
           LEFT JOIN :reg G ON G."OT" = K."OT" AND G."OE" = K."OE" AND G."ItemCode" = K."ItemCode"
           LEFT JOIN :osum S ON S."OT" = K."OT" AND S."OE" = K."OE"
           LEFT JOIN :rat R ON R."ItemCode" = K."ItemCode";
    -- 可结转 = 期初在产品 + 本期领料（四项）
    m2 = SELECT M.*, M."PIM" - M."PCM" + M."NM" AS "AM", M."PIF" - M."PCF" + M."NF" AS "AF",
                M."PIL" - M."PCL" + M."NL" AS "AL", M."PIS" - M."PCS" + M."NS" AS "ASb"
           FROM :m1 M;
    -- 完工材料（= 旧 Amount − 制造 − 人工 − 委外）分到材料行：有 0321_OWOR1_REG 按它的比例，没有按可结转金额，都没有平均分
    ow = SELECT "OT", "OE", SUM("W") AS "WT", SUM("AM" + "AF" + "AL" + "ASb") AS "AT", COUNT(*) AS "Cnt"
           FROM :m2 WHERE "ItemCode" <> '#SUBFEE' GROUP BY "OT", "OE";
    m3 = SELECT M.*,
                CASE WHEN M."ItemCode" = '#SUBFEE' THEN M."AM" + M."AF" + M."AL" + M."ASb"   -- 委外加工费当期全部转出（旧框架口径）
                     ELSE (IFNULL(S."A", 0) - IFNULL(S."F", 0) - IFNULL(S."L", 0) - IFNULL(S."S", 0))
                          * CASE WHEN W."WT" <> 0 THEN M."W" / W."WT"
                                 WHEN W."AT" <> 0 THEN (M."AM" + M."AF" + M."AL" + M."ASb") / W."AT"
                                 ELSE 1.0 / W."Cnt" END END AS "CT"
           FROM :m2 M
           LEFT JOIN :osum S ON S."OT" = M."OT" AND S."OE" = M."OE"
           LEFT JOIN :ow W ON W."OT" = M."OT" AND W."OE" = M."OE";
    -- 结转四项按本行可结转的构成拆（可结转为 0 时按材料比例），截至期末已关闭的订单剩余全部转关单差异，其余留作期末在产品
    m4 = SELECT M.*,
                CASE WHEN M."AM" + M."AF" + M."AL" + M."ASb" <> 0 THEN M."CT" * M."AM" / (M."AM" + M."AF" + M."AL" + M."ASb")
                     WHEN M."ItemCode" = '#SUBFEE' THEN 0 ELSE M."CT" * M."rM" END AS "CM",
                CASE WHEN M."AM" + M."AF" + M."AL" + M."ASb" <> 0 THEN M."CT" * M."AF" / (M."AM" + M."AF" + M."AL" + M."ASb")
                     WHEN M."ItemCode" = '#SUBFEE' THEN 0 ELSE M."CT" * M."rF" END AS "CF",
                CASE WHEN M."AM" + M."AF" + M."AL" + M."ASb" <> 0 THEN M."CT" * M."AL" / (M."AM" + M."AF" + M."AL" + M."ASb")
                     WHEN M."ItemCode" = '#SUBFEE' THEN 0 ELSE M."CT" * M."rL" END AS "CL",
                CASE WHEN M."AM" + M."AF" + M."AL" + M."ASb" <> 0 THEN M."CT" * M."ASb" / (M."AM" + M."AF" + M."AL" + M."ASb")
                     WHEN M."ItemCode" = '#SUBFEE' THEN M."CT" ELSE M."CT" * M."rS" END AS "CS",
                CASE WHEN O."StatusAtEnd" = 'CLOSED' THEN 'Y' ELSE 'N' END AS "Cls"
           FROM :m3 M
           JOIN "MTC_CA_S_ORDER" O ON O."RunId" = :rid AND O."OrderType" = M."OT" AND O."OrderEntry" = M."OE";
    INSERT INTO "MTC_CA_R_ORDER_MAT" ("FcCode", "RunType", "Scenario", "RunId", "OrderType", "OrderEntry", "ItemCode",
        "OpenIssQty", "OpenIssMat", "OpenIssMfg", "OpenIssLab", "OpenIssSub", "OpenCarMat", "OpenCarMfg", "OpenCarLab", "OpenCarSub",
        "IssQty", "IssMat", "IssMfg", "IssLab", "IssSub", "Ratio", "CarMat", "CarMfg", "CarLab", "CarSub",
        "WipMat", "WipMfg", "WipLab", "WipSub", "ClsMat", "ClsMfg", "ClsLab", "ClsSub")
    SELECT :FcCode, 'H', 'LEGACY', :rid, M."OT", M."OE", LEFT(M."ItemCode", 50),
           M."PQ", M."PIM", M."PIF", M."PIL", M."PIS", M."PCM", M."PCF", M."PCL", M."PCS",
           M."NQ", M."NM", M."NF", M."NL", M."NS",
           CASE WHEN M."AM" + M."AF" + M."AL" + M."ASb" <> 0 THEN M."CT" / (M."AM" + M."AF" + M."AL" + M."ASb") END,
           M."CM", M."CF", M."CL", M."CS",
           CASE WHEN M."Cls" = 'Y' THEN 0 ELSE M."AM" - M."CM" END, CASE WHEN M."Cls" = 'Y' THEN 0 ELSE M."AF" - M."CF" END,
           CASE WHEN M."Cls" = 'Y' THEN 0 ELSE M."AL" - M."CL" END, CASE WHEN M."Cls" = 'Y' THEN 0 ELSE M."ASb" - M."CS" END,
           CASE WHEN M."Cls" = 'Y' THEN M."AM" - M."CM" ELSE 0 END, CASE WHEN M."Cls" = 'Y' THEN M."AF" - M."CF" ELSE 0 END,
           CASE WHEN M."Cls" = 'Y' THEN M."AL" - M."CL" ELSE 0 END, CASE WHEN M."Cls" = 'Y' THEN M."ASb" - M."CS" ELSE 0 END
      FROM :m4 M;
    nMat := ::ROWCOUNT;

    -- 订单：完工成本四项 = 各材料结转 + 本级分摊（制造 3LabAmount、人工 2ManExp）；在产品、关单差异 = 订单 × 材料合计
    INSERT INTO "MTC_CA_R_ORDER" ("FcCode", "RunType", "Scenario", "RunId", "OrderType", "OrderEntry", "WorType", "ItemCode", "iLevel",
        "PlannedQty", "PrevRecvQty", "RecvQty", "Ratio", "ClosedInFc", "AllocMfg", "AllocLab",
        "CostMat", "CostMfg", "CostLab", "CostSub", "CostAmt", "UnitCost", "WipAmt", "CloseDifAmt")
    SELECT :FcCode, 'H', 'LEGACY', :rid, O."OrderType", O."OrderEntry", O."WorType", O."ItemCode",
           COALESCE(S."Lv", V."iLevel", -1), O."PlannedQty", O."PrevRecvQty", O."RecvQty",
           CASE WHEN O."RecvQty" <> 0 AND IFNULL(O."PlannedQty", 0) > 0 THEN LEAST((O."PrevRecvQty" + O."RecvQty") / O."PlannedQty", 1) END,
           CASE WHEN O."StatusAtEnd" = 'CLOSED' THEN 'Y' ELSE 'N' END,
           IFNULL(S."F", 0), IFNULL(S."L", 0),
           IFNULL(M."CM", 0), IFNULL(M."CF", 0) + IFNULL(S."F", 0), IFNULL(M."CL", 0) + IFNULL(S."L", 0), IFNULL(M."CS", 0),
           IFNULL(M."CM", 0) + IFNULL(M."CF", 0) + IFNULL(S."F", 0) + IFNULL(M."CL", 0) + IFNULL(S."L", 0) + IFNULL(M."CS", 0),
           CASE WHEN O."RecvQty" <> 0 THEN (IFNULL(M."CM", 0) + IFNULL(M."CF", 0) + IFNULL(S."F", 0) + IFNULL(M."CL", 0) + IFNULL(S."L", 0) + IFNULL(M."CS", 0)) / O."RecvQty" END,
           IFNULL(M."Wip", 0), IFNULL(M."Cls", 0)
      FROM "MTC_CA_S_ORDER" O
      LEFT JOIN :osum S ON S."OT" = O."OrderType" AND S."OE" = O."OrderEntry"
      LEFT JOIN (SELECT "OrderType", "OrderEntry", SUM("CarMat") AS "CM", SUM("CarMfg") AS "CF", SUM("CarLab") AS "CL", SUM("CarSub") AS "CS",
                        SUM("WipMat" + "WipMfg" + "WipLab" + "WipSub") AS "Wip", SUM("ClsMat" + "ClsMfg" + "ClsLab" + "ClsSub") AS "Cls"
                   FROM "MTC_CA_R_ORDER_MAT" WHERE "RunId" = :rid GROUP BY "OrderType", "OrderEntry") M
             ON M."OrderType" = O."OrderType" AND M."OrderEntry" = O."OrderEntry"
      LEFT JOIN (SELECT "ItemCode", MAX("iLevel") AS "iLevel" FROM "U_COILV" WHERE "FcCode" = :FcCode GROUP BY "ItemCode") V ON V."ItemCode" = O."ItemCode"
     WHERE O."RunId" = :rid;

    -- 费用分配：旧框架没有费用池明细，一个虚拟池 LEGACY，按订单列分摊额（没有工时）
    INSERT INTO "MTC_CA_R_ALLOC" ("FcCode", "RunType", "Scenario", "RunId", "PoolCode", "Elem", "OrderType", "OrderEntry",
                                  "Hours", "RecvQty", "Weight", "Ratio", "Amount")
    SELECT :FcCode, 'H', 'LEGACY', :rid, 'LEGACY', X."Elem", X."OT", X."OE", NULL, X."Rq", NULL,
           X."Amt" / NULLIF(SUM(X."Amt") OVER (PARTITION BY X."Elem"), 0), X."Amt"
      FROM (SELECT "OT", "OE", "Rq", 'MFG' AS "Elem", "F" AS "Amt" FROM :osum WHERE "F" <> 0
            UNION ALL
            SELECT "OT", "OE", "Rq", 'LAB', "L" FROM :osum WHERE "L" <> 0) X;
    INSERT INTO "MTC_CA_R_POOL" ("FcCode", "RunType", "Scenario", "RunId", "PoolCode", "Elem", "Src", "Amount")
    SELECT :FcCode, 'H', 'LEGACY', :rid, 'LEGACY', "Elem", 'LEGACY', SUM("Amount")
      FROM "MTC_CA_R_ALLOC" WHERE "RunId" = :rid GROUP BY "Elem";

    -- ---------------- 凭证底稿：0801 / 0802 ----------------
    INSERT INTO "MTC_CA_R_JDT" ("FcCode", "RunType", "Scenario", "RunId", "TransCode", "LineNo", "TransName", "RefDate",
                                "AcctCode", "Debit", "Credit", "OcrCode", "Project")
    SELECT :FcCode, 'H', 'LEGACY', :rid, LEFT(J."TransCode", 10),
           ROW_NUMBER() OVER (PARTITION BY J."TransCode" ORDER BY J."Line_ID", J."AcctCode"),
           LEFT(J."TransName", 100), IFNULL(J."RefDate", :d1), LEFT(J."AcctCode", 15),
           ROUND(IFNULL(J."Debit", 0), 2), ROUND(IFNULL(J."Credit", 0), 2), LEFT(J."ProfitCode", 20), LEFT(J."Project", 20)
      FROM "MTC_COST_0801_TOOJDT" J
     WHERE J."FcCode" = :FcCode AND J."TransCode" IS NOT NULL;
    nJdt := ::ROWCOUNT;
    js = SELECT LEFT(B."TransCode", 10) AS "TC", LEFT(B."U_AcctCode", 15) AS "Acct", LEFT(B."U_OcrCode1", 20) AS "Ocr", LEFT(B."U_Project", 20) AS "Prj",
                ROUND(IFNULL(B."U_Debit", 0) - IFNULL(B."U_Credit", 0), 2) AS "Amt",
                CASE WHEN B."U_ObjType" IS NOT NULL AND B."U_DocEntry" IS NOT NULL AND B."U_LineNum" IS NOT NULL THEN 'DOC' ELSE 'LEGACY' END AS "ST",
                CASE WHEN B."U_ObjType" IS NOT NULL AND B."U_DocEntry" IS NOT NULL AND B."U_LineNum" IS NOT NULL
                     THEN B."U_ObjType" || '-' || TO_NVARCHAR(B."U_DocEntry") || '-' || TO_NVARCHAR(B."U_LineNum") END AS "SK",
                LEFT(TRIM(IFNULL(B."U_Type", '') || ' ' || IFNULL(B."U_ItemCode", '') || ' ' || IFNULL(B."U_LineMemo", '')), 200) AS "Note"
           FROM "MTC_COST_0802_OJDTBASEDETAIL" B
          WHERE B."FcCode" = :FcCode AND B."TransCode" IS NOT NULL
            AND ROUND(IFNULL(B."U_Debit", 0) - IFNULL(B."U_Credit", 0), 2) <> 0;
    -- 0802 与分录（凭证代码 × 科目 × 成本中心 × 项目）对不上的差额补一行，来源合计 = 分录合计
    jd = SELECT IFNULL(J."TC", S."TC") AS "TC", IFNULL(J."Acct", S."Acct") AS "Acct", IFNULL(J."Ocr", S."Ocr") AS "Ocr", IFNULL(J."Prj", S."Prj") AS "Prj",
                IFNULL(J."Amt", 0) - IFNULL(S."Amt", 0) AS "Amt"
           FROM (SELECT "TransCode" AS "TC", "AcctCode" AS "Acct", "OcrCode" AS "Ocr", "Project" AS "Prj", SUM("Debit" - "Credit") AS "Amt"
                   FROM "MTC_CA_R_JDT" WHERE "RunId" = :rid GROUP BY "TransCode", "AcctCode", "OcrCode", "Project") J
           FULL JOIN (SELECT "TC", "Acct", "Ocr", "Prj", SUM("Amt") AS "Amt" FROM :js GROUP BY "TC", "Acct", "Ocr", "Prj") S
             ON S."TC" = J."TC" AND IFNULL(S."Acct", '') = IFNULL(J."Acct", '') AND IFNULL(S."Ocr", '') = IFNULL(J."Ocr", '') AND IFNULL(S."Prj", '') = IFNULL(J."Prj", '');
    INSERT INTO "MTC_CA_R_JDT_SRC" ("FcCode", "RunType", "Scenario", "RunId", "SrcId", "TransCode", "AcctCode", "OcrCode", "Project",
                                    "Amount", "SrcType", "SrcKey", "Note")
    SELECT :FcCode, 'H', 'LEGACY', :rid, ROW_NUMBER() OVER (ORDER BY X."TC", X."K", X."Acct"), X."TC", X."Acct", X."Ocr", X."Prj", X."Amt", X."ST", X."SK", X."Note"
      FROM (SELECT "TC", "Acct", "Ocr", "Prj", "Amt", "ST", "SK", "Note", 0 AS "K" FROM :js
            UNION ALL
            SELECT "TC", "Acct", "Ocr", "Prj", "Amt", 'LEGACY', NULL, '旧 0802 没有对应来源明细的差额', 1 FROM :jd WHERE ABS("Amt") >= 0.005) X;

    -- ---------------- 收尾 ----------------
    INSERT INTO "MTC_CA_RUN_STEP" ("RunId", "StepNo", "StepCode", "StartTime", "EndTime", "RowCnt", "Status", "Msg")
    SELECT :rid, 1, 'LEGACY', "StartTime", CURRENT_TIMESTAMP, :nLine + :nItem + :nOrd + :nMat + :nJdt, 'OK',
           '旧框架回填：单据行 ' || :nLine || '，物料 ' || :nItem || '，订单 ' || :nOrd || '，订单 × 材料 ' || :nMat || '，凭证分录 ' || :nJdt
      FROM "MTC_CA_RUN" WHERE "RunId" = :rid;
    oMsg := :FcCode || ' 回填完成：单据行 ' || :nLine || '，物料 ' || :nItem || '，订单 ' || :nOrd || '，凭证分录 ' || :nJdt
            || CASE WHEN :prevRid IS NULL THEN '；期初取自旧框架 ' || IFNULL(:prevFc, '（无上期）') ELSE '；期初取自上期历史运行 #' || :prevRid END
            || CASE WHEN :nTail > 0 THEN '；' || :nTail || ' 个物料旧框架期末 ≠ 期初 + 收发，差额记尾差（见 22_legacy_verify.sql L07）' ELSE '' END
            || CASE WHEN :nDup > 0 THEN '；' || :nDup || ' 张本期无完工的订单剔除了旧框架重复计入的同号订单制造 / 人工（#28，见 L02）' ELSE '' END;
    UPDATE "MTC_CA_RUN" SET "Status" = 'OK', "EndTime" = CURRENT_TIMESTAMP, "Msg" = LEFT(:oMsg, 2000) WHERE "RunId" = :rid;
    -- 只留这一期最后一次回填的明细（同运行键 FcCode × H × LEGACY 的其他运行）
    CALL "MTC_CA_P_RUN_CLEAN"(:rid, 'OK', nCln);
    oCode := 0;
END
@@
