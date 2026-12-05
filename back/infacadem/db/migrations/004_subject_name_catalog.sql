-- Catálogo base de nombres canónicos de asignaturas universitarias comunes
-- (5_2_3). Lo usa GET /subject-names/suggest para recomendar un nombre
-- limpio al crear un curso y mostrar similares (evita "calculo 2",
-- "Calc II" y "Cálculo II" como ramos distintos). Idempotente: se aplica
-- también sobre bases ya creadas con init.sql.
CREATE TABLE IF NOT EXISTS academic.subject_name_catalog (
    name varchar(200) PRIMARY KEY
);

INSERT INTO academic.subject_name_catalog (name) VALUES
    ('Cálculo I'), ('Cálculo II'), ('Cálculo III'), ('Cálculo Diferencial'),
    ('Cálculo Integral'), ('Cálculo Vectorial'), ('Precálculo'),
    ('Álgebra'), ('Álgebra I'), ('Álgebra II'), ('Álgebra Lineal'),
    ('Ecuaciones Diferenciales'), ('Matemáticas Discretas'),
    ('Matemáticas Generales'), ('Introducción a la Matemática'),
    ('Geometría Analítica'), ('Análisis Numérico'), ('Métodos Numéricos'),
    ('Probabilidad y Estadística'), ('Estadística'), ('Estadística Descriptiva'),
    ('Estadística Inferencial'), ('Investigación de Operaciones'),
    ('Física I'), ('Física II'), ('Física III'), ('Física Mecánica'),
    ('Electricidad y Magnetismo'), ('Ondas y Óptica'), ('Termodinámica'),
    ('Mecánica de Fluidos'), ('Química General'), ('Química Orgánica'),
    ('Bioquímica'), ('Biología Celular'), ('Biología General'),
    ('Introducción a la Programación'), ('Programación'), ('Programación I'),
    ('Programación II'), ('Programación Orientada a Objetos'),
    ('Programación Web'), ('Programación Avanzada'), ('Estructuras de Datos'),
    ('Algoritmos y Estructuras de Datos'), ('Análisis de Algoritmos'),
    ('Bases de Datos'), ('Bases de Datos II'), ('Sistemas Operativos'),
    ('Redes de Computadores'), ('Arquitectura de Computadores'),
    ('Ingeniería de Software'), ('Ingeniería de Requisitos'),
    ('Desarrollo de Aplicaciones Móviles'), ('Desarrollo Web'),
    ('Inteligencia Artificial'), ('Aprendizaje Automático'),
    ('Sistemas Inteligentes'), ('Computación Gráfica'), ('Compiladores'),
    ('Teoría de Grafos'), ('Teoría de la Computación'),
    ('Lenguajes de Programación'), ('Seguridad Informática'),
    ('Sistemas de Información'), ('Gestión de Proyectos'),
    ('Taller de Integración'), ('Proyecto de Título'), ('Práctica Profesional'),
    ('Economía'), ('Microeconomía'), ('Macroeconomía'), ('Contabilidad'),
    ('Contabilidad General'), ('Finanzas'), ('Administración'),
    ('Administración de Empresas'), ('Marketing'), ('Derecho Civil'),
    ('Derecho Constitucional'), ('Introducción al Derecho'),
    ('Anatomía'), ('Fisiología'), ('Psicología General'),
    ('Metodología de la Investigación'), ('Comunicación Oral y Escrita'),
    ('Inglés I'), ('Inglés II'), ('Inglés III'), ('Inglés IV'),
    ('Ética Profesional'), ('Antropología Cristiana'), ('Filosofía'),
    ('Dibujo Técnico'), ('Resistencia de Materiales'), ('Mecánica Racional'),
    ('Circuitos Eléctricos'), ('Electrónica'), ('Sistemas Digitales'),
    ('Señales y Sistemas'), ('Control Automático')
ON CONFLICT (name) DO NOTHING;
