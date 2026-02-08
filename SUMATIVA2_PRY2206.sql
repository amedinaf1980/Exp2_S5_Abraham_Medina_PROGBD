VARIABLE v_periodo NUMBER 
EXEC :v_periodo := EXTRACT(YEAR FROM SYSDATE) - 1;

DECLARE
    -- Tipos de transacción a procesar (según pauta)
    TYPE t_varray_tipo IS VARRAY(2) OF VARCHAR2(40);
    v_tipos t_varray_tipo := t_varray_tipo(
        'Avance en Efectivo',
        'Súper Avance en Efectivo'
    );

    -- Registro para manejar una transacción
    TYPE r_detalle IS RECORD (
        numrun                   NUMBER,
        dvrun                    VARCHAR2(1),
        nro_tarjeta              NUMBER,
        fecha_transaccion        DATE,
        tipo_transaccion         VARCHAR2(40),
        monto_total_transaccion  NUMBER
    );

    v_reg r_detalle;

    -- Variables de control
    v_aporte_sbif     NUMBER := 0;
    v_total_registros NUMBER := 0;
    v_contador        NUMBER := 0;

    -- Excepción definida por el usuario
    e_tramo_no_encontrado EXCEPTION;

    -- Cursor de detalle de avances del período
    CURSOR c_detalle IS
        SELECT
            c.numrun,
            c.dvrun,
            tc.nro_tarjeta,
            ttc.fecha_transaccion,
            ttt.nombre_tptran_tarjeta,
            ttc.monto_total_transaccion
        FROM transaccion_tarjeta_cliente ttc
        JOIN tarjeta_cliente tc
              ON tc.nro_tarjeta = ttc.nro_tarjeta
        JOIN cliente c
              ON c.numrun = tc.numrun
        JOIN tipo_transaccion_tarjeta ttt
              ON ttt.cod_tptran_tarjeta = ttc.cod_tptran_tarjeta
        WHERE EXTRACT(YEAR FROM ttc.fecha_transaccion) = :v_periodo
          AND ttt.nombre_tptran_tarjeta IN (
                'Avance en Efectivo',
                'Súper Avance en Efectivo'
          )
        ORDER BY ttc.fecha_transaccion, c.numrun;

    -- Cursor con parámetro para resumen mensual
    CURSOR c_resumen (p_mes NUMBER, p_anno NUMBER, p_tipo VARCHAR2) IS
        SELECT
            ROUND(SUM(ttc.monto_total_transaccion))
        FROM transaccion_tarjeta_cliente ttc
        JOIN tipo_transaccion_tarjeta ttt
              ON ttt.cod_tptran_tarjeta = ttc.cod_tptran_tarjeta
        WHERE EXTRACT(MONTH FROM ttc.fecha_transaccion) = p_mes
          AND EXTRACT(YEAR FROM ttc.fecha_transaccion) = p_anno
          AND ttt.nombre_tptran_tarjeta = p_tipo;

BEGIN
    -- Limpiar tablas antes de procesar
    EXECUTE IMMEDIATE 'TRUNCATE TABLE detalle_aporte_sbif';
    EXECUTE IMMEDIATE 'TRUNCATE TABLE resumen_aporte_sbif';

    -- Total de registros a procesar
    SELECT COUNT(*)
    INTO v_total_registros
    FROM transaccion_tarjeta_cliente ttc
    JOIN tipo_transaccion_tarjeta ttt
      ON ttt.cod_tptran_tarjeta = ttc.cod_tptran_tarjeta
    WHERE EXTRACT(YEAR FROM ttc.fecha_transaccion) = :v_periodo
      AND ttt.nombre_tptran_tarjeta IN (
            'Avance en Efectivo',
            'Súper Avance en Efectivo'
      );

    -- Procesar detalle
    OPEN c_detalle;
    LOOP
        FETCH c_detalle INTO v_reg;
        EXIT WHEN c_detalle%NOTFOUND;

        v_contador := v_contador + 1;

        -- Validación usando VARRAY
        IF v_reg.tipo_transaccion NOT IN (v_tipos(1), v_tipos(2)) THEN
            CONTINUE;
        END IF;

        -- Buscar porcentaje de aporte según tramo
        BEGIN
            SELECT porc_aporte_sbif
            INTO v_aporte_sbif
            FROM tramo_aporte_sbif
            WHERE v_reg.monto_total_transaccion
                  BETWEEN tramo_inf_av_sav AND tramo_sup_av_sav;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                RAISE e_tramo_no_encontrado;
        END;

        -- Calcular aporte SBIF
        v_aporte_sbif :=
            ROUND(v_reg.monto_total_transaccion * v_aporte_sbif / 100);

        -- Insertar detalle
        INSERT INTO detalle_aporte_sbif (
            numrun,
            dvrun,
            nro_tarjeta,
            nro_transaccion,
            fecha_transaccion,
            tipo_transaccion,
            monto_transaccion,
            aporte_sbif
        ) VALUES (
            v_reg.numrun,
            v_reg.dvrun,
            v_reg.nro_tarjeta,
            v_contador,
            v_reg.fecha_transaccion,
            v_reg.tipo_transaccion,
            ROUND(v_reg.monto_total_transaccion),
            v_aporte_sbif
        );

    END LOOP;
    CLOSE c_detalle;

    -- Procesar resumen mensual
    FOR i IN 1 .. v_tipos.COUNT LOOP
        FOR mes IN 1 .. 12 LOOP

            DECLARE
                v_total_mes  NUMBER;
                v_aporte_mes NUMBER;
            BEGIN
                OPEN c_resumen(mes, :v_periodo, v_tipos(i));
                FETCH c_resumen INTO v_total_mes;
                CLOSE c_resumen;

                IF v_total_mes IS NOT NULL THEN

                    -- Buscar porcentaje para total mensual
                    SELECT porc_aporte_sbif
                    INTO v_aporte_mes
                    FROM tramo_aporte_sbif
                    WHERE v_total_mes
                          BETWEEN tramo_inf_av_sav AND tramo_sup_av_sav;

                    -- Calcular aporte mensual
                    v_aporte_mes :=
                        ROUND(v_total_mes * v_aporte_mes / 100);

                    -- Insertar resumen
                    INSERT INTO resumen_aporte_sbif (
                        mes_anno,
                        tipo_transaccion,
                        monto_total_transacciones,
                        aporte_total_abif
                    ) VALUES (
                        LPAD(mes,2,'0') || :v_periodo,
                        v_tipos(i),
                        ROUND(v_total_mes),
                        v_aporte_mes
                    );

                END IF;

            END;

        END LOOP;
    END LOOP;

    -- Confirmar si se procesaron todos los registros
    IF v_contador = v_total_registros THEN
        COMMIT;
    ELSE
        ROLLBACK;
        RAISE_APPLICATION_ERROR(
            -20001,
            'No se procesaron todos los registros'
        );
    END IF;

EXCEPTION
    -- Excepción definida por el usuario
    WHEN e_tramo_no_encontrado THEN
        ROLLBACK;

    -- Excepción predefinida
    WHEN ZERO_DIVIDE THEN
        ROLLBACK;

    -- Excepción no predefinida
    WHEN OTHERS THEN
        ROLLBACK;
END;
/

SELECT *
FROM detalle_aporte_sbif
ORDER BY fecha_transaccion, numrun;

SELECT *
FROM resumen_aporte_sbif
ORDER BY mes_anno, tipo_transaccion;
