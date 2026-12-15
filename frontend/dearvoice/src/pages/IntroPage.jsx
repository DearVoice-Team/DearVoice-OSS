import React, { useEffect, useState, useCallback } from "react";
import { useNavigate } from "react-router-dom";
import "../styles/IntroPage.css";
import letterbefore from "../assets/images/letter-before.png";
import letterafter from "../assets/images/letter-after.png";
import loginlogo from "../assets/icons/loginlogo.svg";
import signuplogo from "../assets/icons/signuplogo.svg";
import googlelogo from "../assets/icons/google.svg";
import axiosInstance from "../apis/axiosInstance";
import { authStorage } from "../utils/authStorage";

function Intro() {
  const [showBefore, setShowBefore] = useState(true);
  const [googleReady, setGoogleReady] = useState(false);
  const navigate = useNavigate();

  useEffect(() => {
    const interval = setInterval(() => {
      setShowBefore((prev) => !prev);
    }, 1200);
    return () => clearInterval(interval);
  }, []);

  useEffect(() => {
    const timer = setInterval(() => {
      if (
        window.google &&
        window.google.accounts &&
        window.google.accounts.id
      ) {
        if (!window.google.__gsi_initialized) {
          window.google.accounts.id.initialize({
            client_id: import.meta.env.VITE_GOOGLE_CLIENT_ID,
            callback: async (response) => {
              const id_token = response.credential;
              if (!id_token) {
                return;
              }
              try {
                const res = await axiosInstance.post(
                  "/api/auth/login/google/",
                  { id_token }
                );
                authStorage.setTokens(res.data.access, res.data.refresh);
                navigate("/home");
              } catch (err) {
                alert("구글 로그인에 실패했습니다.");
              }
            },
          });
          window.google.__gsi_initialized = true;
        }
        setGoogleReady(true);
        clearInterval(timer);
      }
    }, 100);
    return () => clearInterval(timer);
  }, [navigate]);

  const handleGoogleLogin = useCallback(() => {
    if (
      !window.google ||
      !window.google.accounts ||
      !window.google.accounts.id
    ) {
      alert("구글 로그인 준비 중입니다. 잠시 후 다시 시도해주세요.");
      return;
    }
    window.google.accounts.id.prompt();
  }, []);

  return (
    <div className="mobile-wrapper">
      <div className="intro-container">
        <div className="letter-logo">
          <img
            src={letterbefore}
            alt="메일 전"
            className={`letter-img letter-before ${
              showBefore ? "show" : "hide"
            }`}
          />
          <img
            src={letterafter}
            alt="메일 후"
            className={`letter-img letter-after ${
              showBefore ? "hide" : "show"
            }`}
          />
        </div>
        <h1 className="intro-title">Dear Voice</h1>
        <p className="intro-subtitle">
          : A letter that carries your heart in your own voice. (CI/CD 테스트 배포)
        </p>

        <div className="register-buttons">
          <button
            className="google-btn"
            onClick={handleGoogleLogin}
            disabled={!googleReady}
          >
            <img
              src={googlelogo}
              alt="google-login"
              className="intro-google-btn"
            />
            <div className="btn-text">구글로 시작하기</div>
          </button>
          <button className="login-btn" onClick={() => navigate("/login")}>
            <img src={loginlogo} alt="login" className="intro-login-btn" />
            <div className="btn-text">로그인</div>
          </button>

          <button className="signup-btn" onClick={() => navigate("/signup")}>
            <img src={signuplogo} alt="signup" className="intro-signup-btn" />
            <div className="btn-text">회원가입</div>
          </button>
        </div>
      </div>
    </div>
  );
}

export default Intro;
